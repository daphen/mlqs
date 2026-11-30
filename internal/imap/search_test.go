package imap

import (
	"reflect"
	"testing"

	"github.com/emersion/go-imap/v2"
)

func TestParseQuery(t *testing.T) {
	hdr := func(k, v string) []imap.SearchCriteriaHeaderField {
		return []imap.SearchCriteriaHeaderField{{Key: k, Value: v}}
	}
	for _, tc := range []struct {
		q      string
		crit   imap.SearchCriteria
		fromMe bool
	}{
		// the two queries the daemon's Threads view sends
		{q: "is:unread", crit: imap.SearchCriteria{NotFlag: []imap.Flag{imap.FlagSeen}}},
		{q: `from:me -subject:accepted -subject:invitation -subject:"canceled event"`, fromMe: true,
			crit: imap.SearchCriteria{Not: []imap.SearchCriteria{
				{Header: hdr("Subject", "accepted")},
				{Header: hdr("Subject", "invitation")},
				{Header: hdr("Subject", "canceled event")},
			}}},
		{q: "is:starred to:me", crit: imap.SearchCriteria{Flag: []imap.Flag{imap.FlagFlagged}, Header: hdr("To", "me@example.com")}},
		{q: `invoice "march 2024" -spam`, crit: imap.SearchCriteria{
			Text: []string{"invoice", "march 2024"},
			Not:  []imap.SearchCriteria{{Text: []string{"spam"}}},
		}},
		{q: "-from:me", crit: imap.SearchCriteria{Not: []imap.SearchCriteria{{Header: hdr("From", "me@example.com")}}}},
		{q: "http://x.test 10:30", crit: imap.SearchCriteria{Text: []string{"http://x.test", "10:30"}}},
	} {
		got := parseQuery(tc.q, "me@example.com")
		if got.fromMe != tc.fromMe || !reflect.DeepEqual(got.crit, tc.crit) {
			t.Errorf("parseQuery(%q) = %+v fromMe=%v, want %+v fromMe=%v", tc.q, got.crit, got.fromMe, tc.crit, tc.fromMe)
		}
	}
}
