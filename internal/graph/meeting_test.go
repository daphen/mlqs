package graph

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"testing"
	"time"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func jsonResponse(body string) *http.Response {
	return &http.Response{
		StatusCode: http.StatusOK,
		Header:     http.Header{"Content-Type": {"application/json"}},
		Body:       io.NopCloser(strings.NewReader(body)),
	}
}

// fakeInviteGraph serves a conversation of n meeting-request messages that
// all expand to `event`, and hands every calendarView query to views.
func fakeInviteGraph(t *testing.T, n int, event string, views func(url.Values) string) (*Client, map[string]int) {
	t.Helper()
	calls := map[string]int{}
	var list []string
	for i := range n {
		list = append(list, fmt.Sprintf(`{"@odata.type":"#microsoft.graph.eventMessageRequest",
			"id":"message-%d","conversationId":"conversation-1","subject":"Meeting",
			"receivedDateTime":"2026-08-19T11:4%d:14Z","hasAttachments":false,
			"body":{"contentType":"html","content":"<p>Agenda</p>"}}`, i, i))
	}
	return &Client{
		wellKnown: map[string]string{},
		hc: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			switch {
			case r.URL.Path == "/v1.0/me/messages" && r.URL.Query().Get("$filter") != "":
				return jsonResponse(`{"value":[` + strings.Join(list, ",") + `]}`), nil
			case strings.HasPrefix(r.URL.Path, "/v1.0/me/messages/message-"):
				calls["expand"]++
				if got := r.URL.Query().Get("$expand"); got != "microsoft.graph.eventMessage/event" {
					t.Fatalf("unexpected expand: %q", got)
				}
				return jsonResponse(`{"@odata.type":"#microsoft.graph.eventMessageRequest",
					"meetingMessageType":"meetingRequest","responseRequested":true,"event":` + event + `}`), nil
			case r.URL.Path == "/v1.0/me/calendarView":
				calls["calendarView"]++
				return jsonResponse(views(r.URL.Query())), nil
			default:
				t.Fatalf("unexpected Graph request: %s?%s", r.URL.Path, r.URL.RawQuery)
				return nil, nil
			}
		})},
	}, calls
}

func TestGetConversationExpandsEventMessageAndCountsConflicts(t *testing.T) {
	client, _ := fakeInviteGraph(t, 1, `{"id":"event-1","iCalUId":"invite-uid",
		"start":{"dateTime":"2026-09-01T13:00:00","timeZone":"W. Europe Standard Time"},
		"end":{"dateTime":"2026-09-01T14:30:00","timeZone":"W. Europe Standard Time"},
		"location":{"displayName":"Room 9"},
		"responseStatus":{"response":"notResponded"},"showAs":"tentative"}`,
		func(q url.Values) string {
			if got := q.Get("startDateTime"); got != "2026-09-01T11:00:00Z" {
				t.Fatalf("conflict query start = %q, want Windows-zone time converted to UTC", got)
			}
			return `{"value":[
				{"id":"conflict-1","iCalUId":"other-uid","showAs":"busy"},
				{"id":"event-1","iCalUId":"invite-uid","showAs":"tentative"},
				{"id":"free-1","iCalUId":"free-uid","showAs":"free"},
				{"id":"cancelled-1","iCalUId":"cancelled-uid","showAs":"busy","isCancelled":true}
			]}`
		})

	messages, err := client.GetConversation(context.Background(), "conversation-1")
	if err != nil {
		t.Fatal(err)
	}
	if len(messages) != 1 || messages[0].Meeting == nil {
		t.Fatalf("expected one meeting message, got %#v", messages)
	}
	meeting := messages[0].Meeting
	if meeting.EventID != "event-1" || meeting.ICalUID != "invite-uid" || meeting.AllDay {
		t.Fatalf("wrong event identity: %#v", meeting)
	}
	if got := meeting.End.Sub(meeting.Start).Minutes(); got != 90 {
		t.Fatalf("duration = %v minutes, want 90", got)
	}
	if meeting.Location != "Room 9" || meeting.Response != "needsAction" || !meeting.ResponseNeeded {
		t.Fatalf("wrong meeting metadata: %#v", meeting)
	}
	if meeting.ConflictCount != 1 {
		t.Fatalf("conflicts = %d, want 1", meeting.ConflictCount)
	}
}

// The expanded event keeps the organizer's Windows zone; every CLDR zone must
// land on the right instant, not silently on UTC.
func TestGetConversationConvertsOrganizerWindowsZones(t *testing.T) {
	for zone, want := range map[string]string{
		"Pacific Standard Time":        "2026-07-01T20:00:00Z",
		"GMT Standard Time":            "2026-07-01T12:00:00Z",
		"Romance Standard Time":        "2026-07-01T11:00:00Z",
		"Central Europe Standard Time": "2026-07-01T11:00:00Z",
		"FLE Standard Time":            "2026-07-01T10:00:00Z",
		"Eastern Standard Time":        "2026-07-01T17:00:00Z",
		"Central Standard Time":        "2026-07-01T18:00:00Z",
		"India Standard Time":          "2026-07-01T07:30:00Z",
		"UTC":                          "2026-07-01T13:00:00Z",
	} {
		var queried string
		client, _ := fakeInviteGraph(t, 1, `{"id":"event-1",
			"start":{"dateTime":"2026-07-01T13:00:00.0000000","timeZone":"`+zone+`"},
			"end":{"dateTime":"2026-07-01T14:00:00.0000000","timeZone":"`+zone+`"}}`,
			func(q url.Values) string { queried = q.Get("startDateTime"); return `{"value":[]}` })
		messages, err := client.GetConversation(context.Background(), "conversation-1")
		if err != nil {
			t.Fatal(err)
		}
		if got := messages[0].Meeting.Start.UTC().Format(time.RFC3339); got != want || queried != want {
			t.Errorf("%s: start %s, conflict query %s, want %s", zone, got, queried, want)
		}
	}
}

// An all-day invite is a calendar date, not a midnight in the organizer's
// zone: a Tokyo viewer of a Pacific all-day meeting still sees Sep 1-2.
func TestGetConversationKeepsAllDayDates(t *testing.T) {
	tokyo, err := time.LoadLocation("Asia/Tokyo")
	if err != nil {
		t.Fatal(err)
	}
	old := time.Local
	time.Local = tokyo
	t.Cleanup(func() { time.Local = old })

	client, _ := fakeInviteGraph(t, 1, `{"id":"event-1","isAllDay":true,
		"start":{"dateTime":"2026-09-01T00:00:00.0000000","timeZone":"Pacific Standard Time"},
		"end":{"dateTime":"2026-09-03T00:00:00.0000000","timeZone":"Pacific Standard Time"}}`,
		func(q url.Values) string {
			if got := q.Get("startDateTime"); got != "2026-08-31T15:00:00Z" {
				t.Errorf("conflict query start = %q, want the viewer's Sep 1 midnight", got)
			}
			return `{"value":[]}`
		})
	messages, err := client.GetConversation(context.Background(), "conversation-1")
	if err != nil {
		t.Fatal(err)
	}
	m := messages[0].Meeting
	if !m.AllDay || m.Start.Format(time.RFC3339) != "2026-09-01T00:00:00+09:00" ||
		m.End.Format(time.RFC3339) != "2026-09-03T00:00:00+09:00" {
		t.Fatalf("all-day meeting = %v %s..%s", m.AllDay, m.Start, m.End)
	}
}

func TestGetConversationQueriesConflictsOncePerEvent(t *testing.T) {
	client, calls := fakeInviteGraph(t, 3, `{"id":"event-1",
		"start":{"dateTime":"2026-09-01T13:00:00","timeZone":"UTC"},
		"end":{"dateTime":"2026-09-01T14:00:00","timeZone":"UTC"}}`,
		func(url.Values) string { return `{"value":[{"id":"other","showAs":"busy"}]}` })
	messages, err := client.GetConversation(context.Background(), "conversation-1")
	if err != nil {
		t.Fatal(err)
	}
	for _, m := range messages {
		if m.Meeting == nil || m.Meeting.ConflictCount != 1 {
			t.Fatalf("meeting = %#v, want 1 conflict", m.Meeting)
		}
	}
	if calls["expand"] != 3 || calls["calendarView"] != 1 {
		t.Fatalf("calls = %v, want 3 expands and 1 calendarView", calls)
	}
}

func TestSharedInviteExpandsInSharedMailboxWithoutPersonalConflicts(t *testing.T) {
	var paths []string
	client := &Client{
		wellKnown: map[string]string{},
		hc: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			paths = append(paths, r.URL.Path)
			switch r.URL.Path {
			case "/v1.0/users/support@example.test/messages":
				return jsonResponse(`{"value":[{"@odata.type":"#microsoft.graph.eventMessageRequest",
					"id":"M1","conversationId":"C1","subject":"Meeting","receivedDateTime":"2026-08-19T11:40:14Z"}]}`), nil
			case "/v1.0/users/support@example.test/messages/M1":
				return jsonResponse(`{"responseRequested":true,"event":{"id":"E1","iCalUId":"uid-1",
					"start":{"dateTime":"2026-09-01T13:00:00","timeZone":"UTC"},
					"end":{"dateTime":"2026-09-01T14:00:00","timeZone":"UTC"}}}`), nil
			default:
				t.Errorf("shared invite reached %s", r.URL.Path)
				return jsonResponse(`{}`), nil
			}
		})},
	}
	msgs, err := client.GetConversation(context.Background(), wrapID("support@example.test", "C1"))
	if err != nil {
		t.Fatal(err)
	}
	if len(msgs) != 1 || msgs[0].Meeting == nil || msgs[0].Meeting.EventID != "E1" {
		t.Fatalf("shared invite not expanded: %+v (requests %v)", msgs, paths)
	}
	if msgs[0].Meeting.ConflictCount != 0 {
		t.Fatalf("shared invite counted conflicts against the personal calendar")
	}
}
