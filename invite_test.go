package main

import (
	"context"
	"net"
	"testing"

	"mlqs/internal/config"
	"mlqs/internal/provider"
)

type icsInviteProvider struct{ provider.Provider }

func (icsInviteProvider) GetConversation(context.Context, string) ([]provider.Message, error) {
	return []provider.Message{{ID: "m1", Attachments: []provider.Attachment{
		{ID: "a1", Name: "invite.ics", MIME: "text/calendar"}}}}, nil
}

func (icsInviteProvider) FetchAttachment(context.Context, string, string) ([]byte, error) {
	return []byte("BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:ics-uid\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"), nil
}

type rsvpCalendar struct {
	provider.CalendarProvider
	rsvps []string
}

func (c *rsvpCalendar) FindByICalUID(_ context.Context, calID, uid string) (*provider.CalEvent, error) {
	return &provider.CalEvent{ID: "found-" + uid, CalID: calID}, nil
}

func (c *rsvpCalendar) RSVP(_ context.Context, calID, eventID, status string) error {
	c.rsvps = append(c.rsvps, calID+"/"+eventID+"/"+status)
	return nil
}

// Graph invites RSVP by their expanded event id; .ics invites (Gmail, IMAP)
// still resolve the attachment's UID.
func TestRSVPMailByEventIDAndICSFallback(t *testing.T) {
	cal := &rsvpCalendar{}
	d := &daemon{cfg: &config.Config{}, conns: map[net.Conn]struct{}{},
		providers: map[string]provider.Provider{"work": icsInviteProvider{}},
		cals:      map[string]provider.CalendarProvider{"work": cal}}
	c := dialDaemon(t, d)
	c.send(t, command{Type: "rsvpmail", Account: "work", Conv: "c1", ID: "m1", Event: "graph-event", Text: "accepted"})
	if e := c.await(t, "rsvped"); e["id"] != "m1" || e["status"] != "accepted" {
		t.Fatalf("rsvped = %#v", e)
	}
	c.send(t, command{Type: "rsvpmail", Account: "work", Conv: "c1", ID: "m1", Text: "declined"})
	c.await(t, "rsvped")
	if len(cal.rsvps) != 2 || cal.rsvps[0] != "primary/graph-event/accepted" || cal.rsvps[1] != "primary/found-ics-uid/declined" {
		t.Fatalf("rsvps = %#v", cal.rsvps)
	}
}
