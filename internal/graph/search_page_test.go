package graph

import (
	"context"
	"io"
	"net/http"
	"strings"
	"testing"
)

type roundTrip func(*http.Request) (*http.Response, error)

func (f roundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func TestSearchPageFollowsNextLink(t *testing.T) {
	var urls []string
	c := &Client{hc: &http.Client{Transport: roundTrip(func(r *http.Request) (*http.Response, error) {
		urls = append(urls, r.URL.String())
		body := `{"value":[{"id":"m1","conversationId":"c1"}],"@odata.nextLink":"https://graph.microsoft.com/v1.0/me/messages?$skip=50"}`
		if r.URL.Query().Get("$skip") != "" {
			body = `{"value":[{"id":"m2","conversationId":"c2"}]}`
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
	})}}
	first, err := c.SearchPage(context.Background(), "invoice", "", 10)
	if err != nil || first.NextCursor == "" || !strings.Contains(urls[0], "%24top=50") || !strings.Contains(urls[0], "invoice") {
		t.Fatalf("first=%+v err=%v url=%s", first, err, urls[0])
	}
	second, err := c.SearchPage(context.Background(), "invoice", first.NextCursor, 10)
	if err != nil || urls[1] != first.NextCursor || second.NextCursor != "" || second.Conversations[0].ID != "c2" {
		t.Fatalf("second=%+v err=%v urls=%v", second, err, urls)
	}
}
