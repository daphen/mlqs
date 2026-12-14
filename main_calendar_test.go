package main

import (
	"context"
	"net"
	"testing"
	"time"

	"mlqs/internal/config"
	"mlqs/internal/provider"
)

type calendarStub struct{}

func (calendarStub) Calendars(context.Context) ([]provider.Calendar, error) { return nil, nil }
func (calendarStub) Events(context.Context, string, time.Time, time.Time) ([]provider.CalEvent, error) {
	return nil, nil
}
func (calendarStub) RSVP(context.Context, string, string, string) error { return nil }
func (calendarStub) FindByICalUID(context.Context, string, string) (*provider.CalEvent, error) {
	return nil, nil
}
func (calendarStub) Create(context.Context, string, provider.NewEvent) (*provider.CalEvent, error) {
	return nil, nil
}

func TestAccountsPayloadAdvertisesCalendarCapability(t *testing.T) {
	d := &daemon{
		cfg: &config.Config{Accounts: []config.Account{
			{Name: "work", Vendor: "outlook", Email: "work@example.com"},
			{Name: "spam", Vendor: "imap", Email: "spam@example.com"},
		}},
		cals: map[string]provider.CalendarProvider{"work": calendarStub{}},
	}
	payload := d.accountsPayload()
	workspaces, ok := payload["workspaces"].([]map[string]any)
	if !ok || len(workspaces) != 2 {
		t.Fatalf("unexpected workspaces: %#v", payload["workspaces"])
	}
	if workspaces[0]["calendar"] != true {
		t.Fatalf("work calendar capability = %#v", workspaces[0]["calendar"])
	}
	if workspaces[1]["calendar"] != false {
		t.Fatalf("spam calendar capability = %#v", workspaces[1]["calendar"])
	}
}

// Older UIs still ask mail-only accounts; they get an empty answer, not an error.
func TestMailOnlyAccountAnswersEmptyAgenda(t *testing.T) {
	d := &daemon{cfg: &config.Config{}, conns: map[net.Conn]struct{}{},
		providers: map[string]provider.Provider{"spam": expiredProvider{}}, cals: map[string]provider.CalendarProvider{}}
	c := dialDaemon(t, d)
	c.send(t, command{Type: "agenda", Account: "spam", Text: "7"})
	if e := c.await(t, "agenda"); e["account"] != "spam" || len(e["events"].([]any)) != 0 {
		t.Fatalf("agenda = %#v", e)
	}
	c.send(t, command{Type: "calendars", Account: "spam"})
	if e := c.await(t, "calendars"); len(e["calendars"].([]any)) != 0 {
		t.Fatalf("calendars = %#v", e)
	}
}
