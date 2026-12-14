package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net"
	"sort"
	"testing"

	"github.com/emersion/go-imap/v2"
	"github.com/emersion/go-imap/v2/imapserver"
	"github.com/emersion/go-imap/v2/imapserver/imapmemserver"

	"mlqs/internal/config"
	imapprov "mlqs/internal/imap"
	"mlqs/internal/provider"
)

// sentUseSession is the in-memory server with Sent advertised as \Sent, which
// imapmemserver itself cannot do.
type sentUseSession struct{ *imapmemserver.UserSession }

func (sentUseSession) Login(string, string) error { return nil }

func (sentUseSession) List(w *imapserver.ListWriter, _ string, _ []string, _ *imap.ListOptions) error {
	if err := w.WriteList(&imap.ListData{Mailbox: "INBOX", Delim: '/'}); err != nil {
		return err
	}
	return w.WriteList(&imap.ListData{Mailbox: "Sent", Delim: '/', Attrs: []imap.MailboxAttr{imap.MailboxAttrSent}})
}

func TestIMAPThreadsJoinsSentReplies(t *testing.T) {
	user := imapmemserver.NewUser("me@example.com", "pw")
	for _, mb := range []string{"INBOX", "Sent"} {
		if err := user.Create(mb, nil); err != nil {
			t.Fatal(err)
		}
	}
	add := func(mb, from, id, subject, refs string, seen bool) {
		raw := fmt.Sprintf("From: %s\r\nTo: x@example.com\r\nMessage-ID: <%s>\r\nSubject: %s\r\nDate: Mon, 01 Jan 2024 10:%02d:00 +0000\r\n", from, id, subject, len(id))
		if refs != "" {
			raw += "References: <" + refs + ">\r\n"
		}
		raw += "\r\nbody " + subject + "\r\n"
		var flags []imap.Flag
		if seen {
			flags = []imap.Flag{imap.FlagSeen}
		}
		if _, err := user.Append(mb, bytes.NewReader([]byte(raw)), &imap.AppendOptions{Flags: flags}); err != nil {
			t.Fatal(err)
		}
	}
	add("INBOX", "bob@example.com", "q1@x", "Lunch?", "", false)           // unread, I replied
	add("INBOX", "carol@example.com", "c1@x", "Newsletter", "", false)     // unread, not mine
	add("INBOX", "dave@example.com", "d2@x", "Re: Project", "s2@me", true) // reply to my mail
	add("INBOX", "erin@example.com", "e3@x", "Re: Invitation: sync", "s3@me", true)
	add("INBOX", "frank@example.com", "f4@x", "Hello", "", true) // read, not mine
	add("Sent", "me@example.com", "r1@me", "Re: Lunch?", "q1@x", true)
	add("Sent", "me@example.com", "s2@me", "Project", "", true)
	add("Sent", "me@example.com", "s3@me", "Invitation: sync", "", true)

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	srv := imapserver.New(&imapserver.Options{
		InsecureAuth: true,
		NewSession: func(*imapserver.Conn) (imapserver.Session, *imapserver.GreetingData, error) {
			return sentUseSession{imapmemserver.NewUserSession(user)}, nil, nil
		},
	})
	go srv.Serve(ln)
	defer srv.Close()

	port := ln.Addr().(*net.TCPAddr).Port
	p := imapprov.New(imapprov.Config{Email: "me@example.com", Password: "pw",
		IMAPHost: "127.0.0.1", IMAPPort: port, IMAPSecurity: "plain"})
	d := &daemon{
		cfg:       &config.Config{Accounts: []config.Account{{Name: "loopia", Email: "me@example.com"}}},
		providers: map[string]provider.Provider{"loopia": p},
	}

	query := func(cmd command) []provider.Conversation {
		t.Helper()
		client, server := net.Pipe()
		defer client.Close()
		defer server.Close()
		go d.handle(server, cmd)
		var ev struct {
			Type  string                  `json:"type"`
			Items []provider.Conversation `json:"items"`
		}
		if err := json.NewDecoder(client).Decode(&ev); err != nil {
			t.Fatal(err)
		}
		if ev.Type != "conversations" {
			t.Fatalf("event %q, want conversations", ev.Type)
		}
		return ev.Items
	}
	subjects := func(cs []provider.Conversation) []string {
		var out []string
		for _, c := range cs {
			out = append(out, c.Subject)
		}
		sort.Strings(out)
		return out
	}

	got := query(command{Type: "threads", Account: "loopia"})
	if s := fmt.Sprint(subjects(got)); s != "[Lunch? Project]" {
		t.Fatalf("threads = %s, want [Lunch? Project]", s)
	}
	for _, c := range got {
		if c.Subject == "Lunch?" && !c.Unread {
			t.Fatal("replied thread lost its unread state")
		}
	}
	if s := fmt.Sprint(subjects(query(command{Type: "search", Account: "loopia", Query: "lunch"}))); s != "[Lunch?]" {
		t.Fatalf("plain search = %s, want [Lunch?]", s)
	}
}
