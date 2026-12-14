package imap

import (
	"context"
	"sort"
	"strings"

	"github.com/emersion/go-imap/v2"
	"github.com/emersion/go-imap/v2/imapclient"

	"mlqs/internal/provider"
)

// searchFolders are the mailboxes Search looks in. Gmail's equivalent spans all
// mail; plain mailboxes keep conversations in INBOX.
var searchFolders = []string{"INBOX"}

// shortcut: only the newest searchWindow threads per folder and Sent messages are
// joined, widen it if older exchanges go missing from Threads.
const searchWindow = 200

// searchQuery is the daemon's Gmail-style query (is:unread, from:me, -subject:"x",
// plain words) translated to IMAP criteria. from:me is kept out of crit because
// on IMAP my mail lives in Sent and has to be joined back to INBOX threads.
type searchQuery struct {
	crit   imap.SearchCriteria
	fromMe bool
}

func parseQuery(q, me string) searchQuery {
	var out searchQuery
	for _, tok := range splitQuery(q) {
		neg := len(tok) > 1 && tok[0] == '-'
		term := tok
		if neg {
			term = tok[1:]
		}
		var c imap.SearchCriteria
		key, val, _ := strings.Cut(term, ":")
		key = strings.ToLower(key)
		switch {
		case key == "is" && strings.EqualFold(val, "unread"):
			c.NotFlag = []imap.Flag{imap.FlagSeen}
		case key == "is" && strings.EqualFold(val, "starred"):
			c.Flag = []imap.Flag{imap.FlagFlagged}
		case key == "from" && strings.EqualFold(val, "me") && !neg:
			out.fromMe = true
			continue
		case (key == "from" || key == "to" || key == "subject") && val != "":
			if key != "subject" && strings.EqualFold(val, "me") {
				val = me
			}
			c.Header = []imap.SearchCriteriaHeaderField{{Key: strings.ToUpper(key[:1]) + key[1:], Value: val}}
		default:
			c.Text = []string{term}
		}
		if neg {
			out.crit.Not = append(out.crit.Not, c)
		} else {
			out.crit.And(&c)
		}
	}
	return out
}

// splitQuery splits on whitespace outside double quotes and drops the quotes.
func splitQuery(q string) []string {
	var out []string
	var b strings.Builder
	quoted := false
	for _, r := range q {
		switch {
		case r == '"':
			quoted = !quoted
		case !quoted && (r == ' ' || r == '\t' || r == '\n'):
			if b.Len() > 0 {
				out = append(out, b.String())
				b.Reset()
			}
		default:
			b.WriteRune(r)
		}
	}
	if b.Len() > 0 {
		out = append(out, b.String())
	}
	return out
}

// sentLinks returns the Message-IDs of my recent Sent mail matching crit, and the
// ids those messages reference. Any failure leaves the join empty.
func (cl *Client) sentLinks(c *imapclient.Client, crit *imap.SearchCriteria) (ids, refs map[string]bool) {
	ids, refs = map[string]bool{}, map[string]bool{}
	sent := cl.specialMailbox(c, "sent")
	if sent == "" {
		return
	}
	if _, err := c.Select(sent, nil).Wait(); err != nil {
		return
	}
	data, err := c.UIDSearch(crit, nil).Wait()
	if err != nil {
		return
	}
	uids := data.AllUIDs()
	sort.Slice(uids, func(i, j int) bool { return uids[i] > uids[j] })
	if len(uids) > searchWindow {
		uids = uids[:searchWindow]
	}
	for _, m := range cl.fetchThreadMeta(c, sent, uids) {
		if m.messageID != "" {
			ids[m.messageID] = true
		}
		for _, r := range m.refs {
			refs[r] = true
		}
	}
	return
}

func (cl *Client) Search(ctx context.Context, q string, limit int) (provider.Page, error) {
	if limit <= 0 {
		limit = 50
	}
	pq := parseQuery(q, cl.cfg.Email)
	var convs []provider.Conversation
	err := cl.do(ctx, func(c *imapclient.Client) error {
		convs = nil
		sentCrit := &imap.SearchCriteria{}
		if pq.fromMe {
			sentCrit = &pq.crit
		}
		sentIDs, sentRefs := cl.sentLinks(c, sentCrit)

		for _, folder := range searchFolders {
			sel, err := c.Select(folder, nil).Wait()
			if err != nil {
				return err
			}
			crit := pq.crit
			if pq.fromMe {
				crit.Header = append(append([]imap.SearchCriteriaHeaderField(nil), crit.Header...),
					imap.SearchCriteriaHeaderField{Key: "From", Value: cl.cfg.Email})
			}
			data, err := c.UIDSearch(&crit, nil).Wait()
			if err != nil {
				return err
			}
			hits := map[imap.UID]bool{}
			for _, u := range data.AllUIDs() {
				hits[u] = true
			}
			ths, err := cl.threads(c, false)
			if err != nil {
				return err
			}
			if !pq.fromMe {
				ths = filterThreads(ths, hits)
			}
			if len(ths) > searchWindow {
				ths = ths[:searchWindow]
			}
			var need []imap.UID
			for _, t := range ths {
				need = append(need, t.uids...)
			}
			meta := cl.fetchThreadMeta(c, folder, need)
			linked := func(t thread) bool {
				for _, u := range t.uids {
					m := meta[u]
					if sentIDs[m.messageID] || sentRefs[m.messageID] {
						return true
					}
					for _, r := range m.refs {
						if sentIDs[r] {
							return true
						}
					}
				}
				return false
			}
			var keep []thread
			mine := map[imap.UID]bool{}
			hit := func(t thread) bool {
				for _, u := range t.uids {
					if hits[u] {
						return true
					}
				}
				return false
			}
			for _, t := range ths {
				l := linked(t)
				if pq.fromMe && !l && !hit(t) {
					continue
				}
				mine[t.root] = l
				keep = append(keep, t)
				if len(keep) >= limit {
					break
				}
			}
			var all imap.UIDSet
			for _, t := range keep {
				all.AddNum(t.uids...)
			}
			bufs, err := cl.fetchMeta(c, all)
			if err != nil {
				return err
			}
			for _, t := range keep {
				conv := buildConversation(folder, sel.UIDValidity, t, bufs)
				cl.remember(conv.ID, t.uids)
				// my reply sits in Sent, so the INBOX thread alone never names me
				if mine[t.root] && !hasSender(conv, cl.cfg.Email) {
					conv.Senders = append(conv.Senders, provider.Address{Email: cl.cfg.Email})
				}
				convs = append(convs, conv)
			}
		}
		return nil
	})
	if err != nil {
		return provider.Page{}, err
	}
	sort.SliceStable(convs, func(i, j int) bool { return convs[i].Date.After(convs[j].Date) })
	if len(convs) > limit {
		convs = convs[:limit]
	}
	return provider.Page{Conversations: convs}, nil
}

func hasSender(c provider.Conversation, email string) bool {
	for _, s := range c.Senders {
		if strings.EqualFold(s.Email, email) {
			return true
		}
	}
	return false
}
