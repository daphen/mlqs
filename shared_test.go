package main

import (
	"context"
	"encoding/json"
	"net"
	"strings"
	"sync"
	"testing"
	"time"

	"mlqs/internal/cache"
	"mlqs/internal/config"
	"mlqs/internal/provider"
)

const sharedFolder = "shared:support@example.test:SINBOX"

type sharedRuleProvider struct {
	provider.Provider
	mu     sync.Mutex
	marked []string
	hit    chan string
}

func (p *sharedRuleProvider) ListConversations(_ context.Context, folder, _ string, _ int, _ bool) (provider.Page, error) {
	id := "P1"
	if strings.HasPrefix(folder, "shared:") {
		id = "shared:support@example.test:C1"
	}
	return provider.Page{Conversations: []provider.Conversation{{
		ID: id, Subject: "Automated", Unread: true, FolderIDs: []string{folder},
		Senders: []provider.Address{{Email: "noreply@example.test"}},
	}}}, nil
}

func (p *sharedRuleProvider) MarkRead(_ context.Context, id string, _ bool) error {
	p.mu.Lock()
	p.marked = append(p.marked, id)
	p.mu.Unlock()
	p.hit <- id
	return nil
}

func listFolder(t *testing.T, d *daemon, folder, cursor string) []provider.Conversation {
	t.Helper()
	client, server := net.Pipe()
	defer client.Close()
	done := make(chan struct{})
	go func() {
		d.handle(server, command{Type: "conversations", Account: "work", Folder: folder, Cursor: cursor})
		server.Close()
		close(done)
	}()
	var items []provider.Conversation
	dec := json.NewDecoder(client)
	for {
		var ev struct {
			Items []provider.Conversation `json:"items"`
		}
		if err := dec.Decode(&ev); err != nil {
			break
		}
		items = append(items, ev.Items...)
	}
	<-done
	return items
}

func TestPersonalRulesNeverMarkSharedMailRead(t *testing.T) {
	t.Setenv("XDG_DATA_HOME", t.TempDir())
	db, err := cache.Open()
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	p := &sharedRuleProvider{hit: make(chan string, 16)}
	d := &daemon{db: db, providers: map[string]provider.Provider{"work": p}}
	d.setRules([]config.Rule{{ID: "r", SenderEmail: "noreply@"}})

	// first load: fresh page + background unread refresh; second: the cached paint; third: pagination
	var loads [][]provider.Conversation
	for _, cursor := range []string{"", "", "next"} {
		loads = append(loads, listFolder(t, d, sharedFolder, cursor))
	}
	select {
	case id := <-p.hit:
		t.Fatalf("personal rule marked shared mail read: %s", id)
	case <-time.After(200 * time.Millisecond):
	}
	for i, items := range loads {
		if len(items) == 0 || items[0].ID != "shared:support@example.test:C1" {
			t.Fatalf("shared row hidden by a personal rule (load %d): %+v", i, items)
		}
	}

	if items := listFolder(t, d, "INBOX", ""); len(items) != 0 {
		t.Fatalf("personal rule stopped hiding inbox mail: %+v", items)
	}
	select {
	case id := <-p.hit:
		if id != "P1" {
			t.Fatalf("personal auto-read hit %s", id)
		}
	case <-time.After(time.Second):
		t.Fatal("personal inbox auto-read no longer runs")
	}
}

type sharedInviteProvider struct{ provider.Provider }

func (sharedInviteProvider) GetConversation(context.Context, string) ([]provider.Message, error) {
	return []provider.Message{{ID: "shared:support@example.test:M1",
		Attachments: []provider.Attachment{{ID: "A1", Name: "invite.ics", MIME: "text/calendar"}}}}, nil
}

func (sharedInviteProvider) FetchAttachment(context.Context, string, string) ([]byte, error) {
	return []byte("BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:same-meeting\nEND:VEVENT\nEND:VCALENDAR\n"), nil
}

type personalCalendar struct {
	provider.CalendarProvider
	rsvps []string
}

func (c *personalCalendar) FindByICalUID(_ context.Context, calID, uid string) (*provider.CalEvent, error) {
	return &provider.CalEvent{ID: "my-copy-of-" + uid, CalID: calID}, nil
}

func (c *personalCalendar) RSVP(_ context.Context, calID, eventID, status string) error {
	c.rsvps = append(c.rsvps, calID+"/"+eventID+"/"+status)
	return nil
}

func TestSharedInviteRSVPLeavesPersonalCalendarAlone(t *testing.T) {
	// "" is the .ics lookup; an event id is the Graph fast path
	for _, event := range []string{"", "shared-event-1"} {
		cal := &personalCalendar{}
		d := &daemon{providers: map[string]provider.Provider{"work": sharedInviteProvider{}},
			cals: map[string]provider.CalendarProvider{"work": cal}}
		client, server := net.Pipe()
		go func() {
			d.handle(server, command{Type: "rsvpmail", Account: "work", Conv: "shared:support@example.test:C1",
				ID: "shared:support@example.test:M1", Event: event, Text: "accepted"})
			server.Close()
		}()
		var ev map[string]any
		if err := json.NewDecoder(client).Decode(&ev); err != nil {
			t.Fatal(err)
		}
		client.Close()
		if len(cal.rsvps) != 0 {
			t.Fatalf("event %q: shared invite RSVPed the personal calendar: %v", event, cal.rsvps)
		}
		if ev["type"] != "toast" || !strings.Contains(ev["text"].(string), "shared mailbox") {
			t.Fatalf("event %q: shared RSVP event = %#v", event, ev)
		}
	}
}
