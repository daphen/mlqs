package gmail

import (
	"context"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"testing"
	"testing/synctest"
	"time"
)

// TestSearchPagesPaintSoonerAtTheSameQuota pins what the daemon's search page
// size buys on the real paced client: 37 matches, read whole (old: one 50-row
// call) vs in pages of 10 through the cursor (new).
func TestSearchPagesPaintSoonerAtTheSameQuota(t *testing.T) {
	for _, limit := range []int{50, 10} {
		synctest.Test(t, func(t *testing.T) {
			var mu sync.Mutex
			units, lists := 0, 0
			seen := map[string]int{}
			c := quotaClient(func(r *http.Request) (*http.Response, error) {
				mu.Lock()
				defer mu.Unlock()
				path := strings.TrimPrefix(r.URL.Path, "/gmail/v1/users/me")
				units += requestCost(r.Method, path, r.URL.Query())
				if path == "/threads" {
					lists++
					if r.URL.Query().Get("q") != "from:x" {
						t.Errorf("query = %q", r.URL.Query().Get("q"))
					}
					from, _ := strconv.Atoi(r.URL.Query().Get("pageToken"))
					n, _ := strconv.Atoi(r.URL.Query().Get("maxResults"))
					var stubs []string
					for i := from; i < min(from+n, 37); i++ {
						stubs = append(stubs, fmt.Sprintf(`{"id":"t%02d"}`, i))
					}
					next := ""
					if from+n < 37 {
						next = strconv.Itoa(from + n)
					}
					return quotaResponse(200, `{"threads":[`+strings.Join(stubs, ",")+`],"nextPageToken":"`+next+`"}`), nil
				}
				id := strings.TrimPrefix(path, "/threads/")
				seen[id]++
				return quotaResponse(200, `{"id":"`+id+`","messages":[{"id":"m","internalDate":"1700000000000","payload":{"headers":[]}}]}`), nil
			})
			start := time.Now()
			var first time.Duration
			rows, cursor := 0, ""
			for {
				pg, err := c.SearchPage(context.Background(), "from:x", cursor, limit)
				if err != nil {
					t.Fatal(err)
				}
				if first == 0 {
					first = time.Since(start)
				}
				rows += len(pg.Conversations)
				if cursor = pg.NextCursor; cursor == "" {
					break
				}
			}
			t.Logf("limit=%d first-rows=%v all=%v requests=%d units=%d", limit, first, time.Since(start), lists+len(seen), units)
			if rows != 37 || len(seen) != 37 {
				t.Fatalf("rows=%d distinct reads=%d", rows, len(seen))
			}
			for id, n := range seen {
				if n != 1 {
					t.Fatalf("%s read %d times", id, n)
				}
			}
			wantFirst := map[int]time.Duration{50: 18125 * time.Millisecond, 10: 4625 * time.Millisecond}[limit]
			if first != wantFirst || units != 37*40+lists*10 {
				t.Fatalf("first=%v want %v units=%d lists=%d", first, wantFirst, units, lists)
			}
		})
	}
}
