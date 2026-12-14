package graph

import (
	"context"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"sync"
	"testing"

	"golang.org/x/oauth2"

	"mlqs/internal/provider"
)

type toServer struct{ base *url.URL }

func (t toServer) RoundTrip(r *http.Request) (*http.Response, error) {
	r = r.Clone(r.Context())
	r.URL.Scheme, r.URL.Host = t.base.Scheme, t.base.Host
	return http.DefaultTransport.RoundTrip(r)
}

// fixtureClient is a real graph.New client whose HTTPS traffic lands on a local fixture.
func fixtureClient(t *testing.T, shared ...string) (*Client, func() []string) {
	t.Helper()
	var mu sync.Mutex
	var calls []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		path := strings.TrimPrefix(r.URL.Path, "/v1.0")
		mu.Lock()
		calls = append(calls, r.Method+" "+path)
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		msgs := `{"value":[{"id":"M1","conversationId":"C1","subject":"Ticket","isRead":false,"hasAttachments":true,"parentFolderId":"SINBOX","receivedDateTime":"2026-01-02T03:04:05Z","from":{"emailAddress":{"address":"cust@example.test"}}}]}`
		switch {
		case strings.HasPrefix(path, "/users/denied@example.test/"):
			w.WriteHeader(403)
			w.Write([]byte(`{"error":{"message":"Access is denied."}}`))
		case path == "/me/mailFolders":
			w.Write([]byte(`{"value":[{"id":"MYINBOX","displayName":"Inbox","wellKnownName":"inbox","unreadItemCount":2}]}`))
		case strings.HasPrefix(path, "/me/mailFolders/"):
			w.Write([]byte(`{"id":"MY` + strings.ToUpper(strings.TrimPrefix(path, "/me/mailFolders/")) + `"}`))
		case path == "/users/support@example.test/mailFolders/inbox":
			w.Write([]byte(`{"id":"SINBOX","totalItemCount":7}`))
		case path == "/users/support@example.test/mailFolders/archive":
			w.Write([]byte(`{"id":"SARCHIVE"}`))
		case path == "/users/support@example.test/mailFolders/SINBOX/messages",
			path == "/users/support@example.test/messages":
			w.Write([]byte(msgs))
		case path == "/users/support@example.test/messages/M1/attachments":
			w.Write([]byte(`{"value":[{"id":"A1","name":"invite.ics","contentType":"text/calendar","size":3}]}`))
		case path == "/users/support@example.test/messages/M1/attachments/A1":
			w.Write([]byte(`{"id":"A1","contentBytes":"aGk="}`))
		default:
			w.Write([]byte(`{}`))
		}
	}))
	t.Cleanup(srv.Close)
	base, _ := url.Parse(srv.URL)
	c := New(context.Background(), oauth2.StaticTokenSource(&oauth2.Token{AccessToken: "synthetic"}))
	c.hc.Transport = &oauth2.Transport{Source: oauth2.StaticTokenSource(&oauth2.Token{AccessToken: "synthetic"}), Base: toServer{base}}
	c.SharedMailboxes = shared
	return c, func() []string {
		mu.Lock()
		defer mu.Unlock()
		out := calls
		calls = nil
		return out
	}
}

func onlyShared(t *testing.T, op string, calls []string) {
	t.Helper()
	if len(calls) == 0 {
		t.Fatalf("%s made no requests", op)
	}
	for _, c := range calls {
		if !strings.Contains(c, " /users/support@example.test/") {
			t.Fatalf("%s left the shared mailbox: %v", op, calls)
		}
	}
}

func TestSharedMailboxRoutesListOpenReadMoveThroughUsers(t *testing.T) {
	ctx := context.Background()
	c, calls := fixtureClient(t, "support@example.test")

	fs, err := c.ListFolders(ctx)
	if err != nil {
		t.Fatal(err)
	}
	last := fs[len(fs)-1]
	if last.ID != "shared:support@example.test:SINBOX" || last.Role != "shared" || last.Name != "support" || last.Unread != 0 || last.Total != 7 {
		t.Fatalf("shared folder row = %+v", last)
	}
	calls()

	pg, err := c.ListConversations(ctx, last.ID, "", 50, false)
	if err != nil {
		t.Fatal(err)
	}
	onlyShared(t, "list", calls())
	if len(pg.Conversations) != 1 || pg.Conversations[0].ID != "shared:support@example.test:C1" ||
		pg.Conversations[0].FolderIDs[0] != "shared:support@example.test:SINBOX" {
		t.Fatalf("listed rows not namespaced: %+v", pg.Conversations)
	}
	conv := pg.Conversations[0].ID

	msgs, err := c.GetConversation(ctx, conv)
	if err != nil {
		t.Fatal(err)
	}
	onlyShared(t, "open", calls())
	if len(msgs) != 1 || msgs[0].ID != "shared:support@example.test:M1" || msgs[0].ConvID != conv {
		t.Fatalf("opened messages not namespaced: %+v", msgs)
	}
	if _, err := c.FetchAttachment(ctx, msgs[0].ID, "A1"); err != nil {
		t.Fatal(err)
	}
	onlyShared(t, "attachment", calls())

	if err := c.MarkRead(ctx, conv, true); err != nil {
		t.Fatal(err)
	}
	got := calls()
	onlyShared(t, "read", got)
	if got[len(got)-1] != "PATCH /users/support@example.test/messages/M1" {
		t.Fatalf("read calls = %v", got)
	}

	if err := c.Archive(ctx, conv); err != nil {
		t.Fatal(err)
	}
	got = calls()
	onlyShared(t, "move", got)
	if got[len(got)-1] != "POST /users/support@example.test/messages/M1/move" {
		t.Fatalf("move calls = %v", got)
	}
}

func TestSharedReplyIsRefusedButForwardSendsFromOwnMailbox(t *testing.T) {
	ctx := context.Background()
	c, calls := fixtureClient(t, "support@example.test")
	to := []provider.Address{{Email: "x@example.test"}}

	err := c.Send(ctx, provider.Draft{To: to, InReplyTo: "shared:support@example.test:M1", ConvID: "shared:support@example.test:C1", BodyText: "hi"})
	if err == nil || !strings.Contains(err.Error(), "shared mailbox") {
		t.Fatalf("shared reply err = %v", err)
	}
	if got := calls(); len(got) != 0 {
		t.Fatalf("refused reply still called Graph: %v", got)
	}

	if err := c.Send(ctx, provider.Draft{To: to, Subject: "Fwd: Ticket", BodyText: "fyi"}); err != nil {
		t.Fatal(err)
	}
	if got := calls(); len(got) != 1 || got[0] != "POST /me/sendMail" {
		t.Fatalf("forward calls = %v", got)
	}
}

func TestUnavailableSharedMailboxKeepsAnErroringRow(t *testing.T) {
	ctx := context.Background()
	c, calls := fixtureClient(t, "denied@example.test")
	fs, err := c.ListFolders(ctx)
	if err != nil {
		t.Fatal(err)
	}
	last := fs[len(fs)-1]
	if last.ID != "shared:denied@example.test:inbox" || last.Role != "shared" || last.Name != "denied (unavailable)" || last.Unread != 0 {
		t.Fatalf("unavailable shared row = %+v", last)
	}
	calls()
	if _, err := c.ListConversations(ctx, last.ID, "", 50, false); err == nil || !strings.Contains(err.Error(), "403") {
		t.Fatalf("opening an unavailable mailbox err = %v", err)
	}
	if got := calls(); len(got) != 1 || got[0] != "GET /users/denied@example.test/mailFolders/inbox/messages" {
		t.Fatalf("unavailable list calls = %v", got)
	}
}
