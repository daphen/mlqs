package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"mlqs/internal/cache"
	"mlqs/internal/config"
	"mlqs/internal/provider"

	"golang.org/x/oauth2"
)

// searchFake answers by query: "slow…" waits 700ms, "fail…" errors, "partial"
// errors only on home, "expired" is an expired session on home, "flaky" fails
// its first call per account, "none" matches nothing, "many<N>" has N matches
// and returns at most limit of them, like the real IMAP Search.
type searchFake struct {
	provider.Provider
	account  string
	mu       sync.Mutex
	calls    map[string]int
	canceled int
}

func (p *searchFake) Search(ctx context.Context, q string, limit int) (provider.Page, error) {
	p.mu.Lock()
	if p.calls == nil {
		p.calls = map[string]int{}
	}
	p.calls[q]++
	n := p.calls[q]
	p.mu.Unlock()
	if strings.HasPrefix(q, "slow") {
		select {
		case <-ctx.Done():
			p.mu.Lock()
			p.canceled++
			p.mu.Unlock()
			return provider.Page{}, ctx.Err()
		case <-time.After(700 * time.Millisecond):
		}
	}
	switch {
	case strings.Contains(q, "fail"), q == "partial" && p.account == "home", q == "flaky" && n == 1:
		return provider.Page{}, errors.New("gmail: 500 backend error")
	case q == "expired" && p.account == "home":
		return provider.Page{}, &oauth2.RetrieveError{ErrorCode: "invalid_grant"}
	case q == "none":
		return provider.Page{}, nil
	case strings.HasPrefix(q, "many"):
		n, _ := strconv.Atoi(strings.TrimPrefix(q, "many"))
		var page provider.Page
		for i := range min(n, limit) {
			page.Conversations = append(page.Conversations, fakeConv(fmt.Sprintf("%s-%s-%02d", p.account, q, i)))
		}
		return page, nil
	}
	return provider.Page{Conversations: []provider.Conversation{fakeConv(p.account + "-" + q)}, NextCursor: "more"}, nil
}

// pagedFake pages 25 matches in cursor order (Gmail/Graph); its pages take 150ms
// and record every (query, cursor, limit) asked for.
type pagedFake struct{ *searchFake }

func (p *pagedFake) SearchPage(ctx context.Context, q, cursor string, limit int) (provider.Page, error) {
	p.mu.Lock()
	if p.calls == nil {
		p.calls = map[string]int{}
	}
	p.calls[fmt.Sprintf("%s@%s/%d", q, cursor, limit)]++
	p.mu.Unlock()
	select {
	case <-ctx.Done():
		p.mu.Lock()
		p.canceled++
		p.mu.Unlock()
		return provider.Page{}, ctx.Err()
	case <-time.After(150 * time.Millisecond):
	}
	if strings.Contains(q, "fail") && cursor != "" {
		return provider.Page{}, errors.New("gmail: 500 backend error")
	}
	from := 0
	fmt.Sscan(cursor, &from)
	var page provider.Page
	for i := from; i < min(from+limit, 25); i++ {
		c := fakeConv(fmt.Sprintf("%s-%s-%02d", p.account, q, i))
		c.Date = time.Unix(1_700_000_000-int64(i)*60, 0)
		page.Conversations = append(page.Conversations, c)
	}
	if from+limit < 25 {
		page.NextCursor = fmt.Sprint(from + limit)
	}
	return page, nil
}

func (p *searchFake) ListFolders(context.Context) ([]provider.Folder, error) {
	return []provider.Folder{{ID: "INBOX", Name: "Inbox", Role: "inbox"}}, nil
}

func (p *searchFake) ListConversations(context.Context, string, string, int, bool) (provider.Page, error) {
	return provider.Page{Conversations: []provider.Conversation{fakeConv(p.account + "-inbox")}}, nil
}

func fakeConv(id string) provider.Conversation {
	return provider.Conversation{ID: id, Subject: id, Date: time.Now(), FolderIDs: []string{"INBOX"},
		Senders: []provider.Address{{Name: "Fake", Email: "fake@example.test"}}}
}

func searchDaemon(t *testing.T, accounts ...string) (*daemon, map[string]*searchFake) {
	t.Helper()
	t.Setenv("XDG_DATA_HOME", t.TempDir())
	db, err := cache.Open()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	d := &daemon{cfg: &config.Config{}, db: db, providers: map[string]provider.Provider{}, conns: map[net.Conn]struct{}{}}
	fakes := map[string]*searchFake{}
	for _, a := range accounts {
		vendor := "gmail"
		if strings.HasPrefix(a, "imap") {
			vendor = "imap"
		}
		d.cfg.Accounts = append(d.cfg.Accounts, config.Account{Name: a, Vendor: vendor})
		if a != "ghost" { // configured but never authorized
			fakes[a] = &searchFake{account: a}
			d.providers[a] = fakes[a]
			if strings.HasPrefix(a, "paged") {
				d.providers[a] = &pagedFake{fakes[a]}
			}
		}
	}
	return d, fakes
}

type searchClient struct {
	enc *json.Encoder
	dec *json.Decoder
	c   net.Conn
}

func dialSearch(t *testing.T, d *daemon) *searchClient {
	client, server := net.Pipe()
	t.Cleanup(func() { client.Close() })
	client.SetDeadline(time.Now().Add(5 * time.Second))
	go d.serve(server)
	sc := &searchClient{json.NewEncoder(client), json.NewDecoder(client), client}
	for i := 0; i < 2; i++ { // workspaces + rules
		sc.next(t)
	}
	return sc
}

func (sc *searchClient) send(t *testing.T, cmd command) {
	if err := sc.enc.Encode(cmd); err != nil {
		t.Fatal(err)
	}
}

func (sc *searchClient) next(t *testing.T) map[string]any {
	t.Helper()
	var e map[string]any
	if err := sc.dec.Decode(&e); err != nil {
		t.Fatal(err)
	}
	return e
}

func TestSearchNewerQuerySupersedesOlder(t *testing.T) {
	d, fakes := searchDaemon(t, "work")
	c := dialSearch(t, d)
	c.send(t, command{Type: "search", Account: "work", Query: "slowA", ID: "1"})
	time.Sleep(50 * time.Millisecond)
	c.send(t, command{Type: "search", Account: "work", Query: "slowA", ID: "2"}) // same-query retry
	e := c.next(t)
	if e["type"] != "conversations" || e["id"] != "2" || e["query"] != "slowA" || e["folder"] != "" {
		t.Fatalf("first reply = %#v, want only search 2", e)
	}
	c.c.SetDeadline(time.Now().Add(300 * time.Millisecond))
	var late map[string]any
	if err := c.dec.Decode(&late); err == nil {
		t.Fatalf("superseded search still answered: %#v", late)
	}
	fakes["work"].mu.Lock()
	defer fakes["work"].mu.Unlock()
	if fakes["work"].canceled != 1 {
		t.Fatalf("superseded provider calls canceled = %d, want 1", fakes["work"].canceled)
	}
}

func TestSearchFailuresCarryTheirRequest(t *testing.T) {
	d, _ := searchDaemon(t, "work", "home", "ghost")
	c := dialSearch(t, d)
	c.send(t, command{Type: "search", Account: "home", Query: "expired", ID: "7"})
	if e := c.next(t); e["type"] != "authRequired" || e["account"] != "home" || e["operation"] != "search" || e["id"] != "7" {
		t.Fatalf("expired search = %#v", e)
	}
	c.send(t, command{Type: "search", Account: "work", Query: "fail", ID: "8"})
	if e := c.next(t); e["type"] != "toast" || e["account"] != "work" || e["operation"] != "search" || e["id"] != "8" {
		t.Fatalf("failed search = %#v", e)
	}
	c.send(t, command{Type: "search", Account: "ghost", Query: "x", ID: "9"})
	if e := c.next(t); e["type"] != "toast" || e["account"] != "ghost" || e["operation"] != "search" || e["id"] != "9" {
		t.Fatalf("unauthorized search = %#v", e)
	}
}

func TestSearchOtherWindowsAndDisconnect(t *testing.T) {
	d, fakes := searchDaemon(t, "work")
	a, b := dialSearch(t, d), dialSearch(t, d)
	a.send(t, command{Type: "search", Account: "work", Query: "slowA", ID: "1"})
	time.Sleep(50 * time.Millisecond)
	b.send(t, command{Type: "search", Account: "work", Query: "slowB", ID: "1"})
	if e := a.next(t); e["query"] != "slowA" {
		t.Fatalf("window A got %#v", e)
	}
	if e := b.next(t); e["query"] != "slowB" {
		t.Fatalf("window B got %#v", e)
	}
	a.send(t, command{Type: "search", Account: "work", Query: "slowC", ID: "2"})
	time.Sleep(50 * time.Millisecond)
	a.c.Close()
	deadline := time.Now().Add(time.Second)
	for {
		fakes["work"].mu.Lock()
		n := fakes["work"].canceled
		fakes["work"].mu.Unlock()
		if n == 1 {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("closing the window left its search running (canceled=%d)", n)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestSearchPagesThroughTheCursor(t *testing.T) {
	d, fakes := searchDaemon(t, "paged", "imap")
	c := dialSearch(t, d)
	var got []string
	cursor := ""
	for {
		c.send(t, command{Type: "search", Account: "paged", Query: "q", ID: "3", Cursor: cursor})
		e := c.next(t)
		if e["id"] != "3" || e["query"] != "q" || e["account"] != "paged" {
			t.Fatalf("page = %#v", e)
		}
		for _, it := range e["items"].([]any) {
			got = append(got, it.(map[string]any)["id"].(string))
		}
		if cursor = e["next"].(string); cursor == "" {
			break
		}
	}
	want := map[string]int{"q@/10": 1, "q@10/10": 1, "q@20/10": 1}
	if len(got) != 25 || got[0] != "paged-q-00" || got[24] != "paged-q-24" || fmt.Sprint(fakes["paged"].calls) != fmt.Sprint(want) {
		t.Fatalf("rows=%d %v calls=%v", len(got), got, fakes["paged"].calls)
	}
	// Search-only (IMAP) answers whole; a cursor it can't resume must not reach the UI
	c.send(t, command{Type: "search", Account: "imap", Query: "q", ID: "4"})
	if e := c.next(t); e["next"] != "" || len(e["items"].([]any)) != 1 {
		t.Fatalf("imap = %#v", e)
	}
}

// TestSearchUI drives the real QML UI (public search field, keys, Backend) against
// this daemon with delayed fake providers on an isolated socket.
// Run: MLQS_UI_E2E=1 go test -run TestSearchUI
func TestSearchUI(t *testing.T) {
	if os.Getenv("MLQS_UI_E2E") == "" {
		t.Skip("set MLQS_UI_E2E=1 (needs quickshell)")
	}
	for _, sc := range []struct {
		name     string
		accounts []string
	}{{"races", []string{"work", "home"}}, {"ghost", []string{"work", "ghost"}}, {"none", nil},
		{"paging", []string{"pagedA", "pagedB", "imap"}}} {
		t.Run(sc.name, func(t *testing.T) {
			d, _ := searchDaemon(t, sc.accounts...)
			tmp := t.TempDir()
			for _, dir := range []string{"runtime", "home", "bin"} {
				if err := os.Mkdir(filepath.Join(tmp, dir), 0o700); err != nil {
					t.Fatal(err)
				}
			}
			ln, err := net.Listen("unix", filepath.Join(tmp, "runtime", "mlqs.sock"))
			if err != nil {
				t.Fatal(err)
			}
			defer ln.Close()
			go func() {
				for {
					c, err := ln.Accept()
					if err != nil {
						return
					}
					go d.serve(c)
				}
			}()
			ui := filepath.Join(tmp, "ui")
			if out, err := exec.Command("cp", "-R", "ui", ui).CombinedOutput(); err != nil {
				t.Fatalf("%v %s", err, out)
			}
			exec.Command("chmod", "-R", "u+w", ui).Run()
			copyFile(t, "ui/shell.qml", filepath.Join(ui, "MlqsWindow.qml"))
			copyFile(t, "test/search.qml", filepath.Join(ui, "shell.qml"))
			f, _ := os.OpenFile(filepath.Join(ui, "qmldir"), os.O_APPEND|os.O_WRONLY, 0)
			f.WriteString("\nMlqsWindow MlqsWindow.qml\n")
			f.Close()
			for name, body := range map[string]string{"mlqs-daemon-ensure": "exit 0", "mlqs": "exit 1"} {
				os.WriteFile(filepath.Join(tmp, "bin", name), []byte("#!/bin/sh\n"+body+"\n"), 0o755)
			}
			imports := os.Getenv("HOME") + "/.local/share/qml:" + filepath.Join(ui, "vendor")
			ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
			defer cancel()
			cmd := exec.CommandContext(ctx, "dbus-run-session", "--", "quickshell", "-p", ui)
			cmd.Env = append(os.Environ(), "HOME="+filepath.Join(tmp, "home"), "XDG_RUNTIME_DIR="+filepath.Join(tmp, "runtime"),
				"PATH="+filepath.Join(tmp, "bin")+":"+os.Getenv("PATH"), "QT_QPA_PLATFORM=offscreen",
				"WAYLAND_DISPLAY=", "DISPLAY=", "QML_IMPORT_PATH="+imports, "QML2_IMPORT_PATH="+imports, "MLQS_SCENARIO="+sc.name)
			out, _ := cmd.CombinedOutput()
			log := string(out)
			if !strings.Contains(log, "PASS: search "+sc.name) || strings.Contains(log, "FAIL") ||
				strings.Contains(log, "TypeError") || strings.Contains(log, "ReferenceError") {
				t.Fatalf("UI search %s:\n%s", sc.name, log)
			}
		})
	}
}

func copyFile(t *testing.T, from, to string) {
	b, err := os.ReadFile(from)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(to, b, 0o644); err != nil {
		t.Fatal(err)
	}
}
