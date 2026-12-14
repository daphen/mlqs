package sanitize

import (
	"strings"
	"testing"
)

func TestRichForwardsAndReplies(t *testing.T) {
	outlookSep := `<div style="border:none;border-top:solid #E1E1E1 1.0pt;padding:3.0pt 0in 0in 0in"><p><b>From:</b> Bo<br><b>Sent:</b> Monday<br><b>To:</b> Anna<br><b>Subject:</b> Offer</p></div>`
	cases := []struct {
		name                string
		subject, html, text string
		want, not           []string
	}{
		{
			name: "apple mail forward (swedish)",
			html: `<html><body dir="auto"><div dir="ltr">Med vänlig hälsning,<div>Anna</div></div>` +
				`<div dir="ltr"><br>Vidarebefordrat mejl:<br><br></div>` +
				`<blockquote type="cite"><div dir="ltr"><b>Från:</b> Bo &lt;bo@example.com&gt;<br><b>Datum:</b> 5 maj 2025<br><b>Ämne:</b> Offert</div></blockquote>` +
				`<blockquote type="cite"><div dir="ltr"><p>Here is the original quote body.</p></div></blockquote></body></html>`,
			want: []string{"Med vänlig hälsning", "Vidarebefordrat mejl:", "bo@example.com", "Here is the original quote body."},
		},
		{
			name: "apple mail forward (english)",
			html: `<div>FYI</div><div><br>Begin forwarded message:<br><br></div>` +
				`<blockquote type="cite"><div><b>From: </b>Bo &lt;bo@example.com&gt;<br><b>Subject: </b>Hi<br><b>Date: </b>May 5</div></blockquote>` +
				`<blockquote type="cite"><div>Original body text</div></blockquote>`,
			want: []string{"FYI", "Original body text", "bo@example.com"},
		},
		{
			name: "gmail forward",
			html: `<div dir="ltr">see below</div><br><div class="gmail_quote"><div dir="ltr" class="gmail_attr">---------- Forwarded message ---------<br>` +
				`From: <b>Bo</b> &lt;bo@example.com&gt;<br>Date: Mon, May 5, 2025<br>Subject: Hi<br>To: &lt;a@example.com&gt;<br></div><br><br>` +
				`<div dir="ltr">Original gmail body</div></div>`,
			want: []string{"see below", "Forwarded message", "Original gmail body"},
		},
		{
			name: "mlqs plain-text forward",
			text: "note\n\n---------- Forwarded message ----------\nFrom: Bo <bo@example.com>\nDate: Mon, 5 May 2025 10:00\nSubject: Hi\nTo: a@example.com\n\nOriginal plain body",
			want: []string{"note", "From: Bo &lt;bo@example.com&gt;", "Original plain body"},
		},
		{
			name: "apple plain-text forward with > lines",
			text: "fyi\n\nBegin forwarded message:\n\n> From: Bo <bo@example.com>\n> Subject: Hi\n>\n> Original quoted plain body",
			want: []string{"fyi", "Original quoted plain body"},
		},
		{
			name: "apple mail reply still stripped",
			html: `<div>Sounds good</div><div><br><blockquote type="cite">On 5 May 2025, at 10:00, Bo &lt;bo@example.com&gt; wrote:<br><br></blockquote></div>` +
				`<blockquote type="cite"><div>OLD HISTORY</div></blockquote>`,
			want: []string{"Sounds good"},
			not:  []string{"OLD HISTORY"},
		},
		{
			name: "gmail reply to a forward still stripped",
			html: `<div dir="ltr">Thanks!</div><div class="gmail_quote"><div class="gmail_attr">On Mon, May 5, 2025 Bo &lt;bo@example.com&gt; wrote:<br></div>` +
				`<blockquote class="gmail_quote"><div>---------- Forwarded message ---------<br>From: X<br>Date: Y<br>Subject: Z<br>OLD HISTORY</div></blockquote></div>`,
			want: []string{"Thanks!"},
			not:  []string{"OLD HISTORY", "Forwarded message"},
		},
		{
			name: "outlook reply still stripped",
			html: `<div>New text</div><div style="border:none;border-top:solid #E1E1E1 1.0pt;padding:3.0pt 0in 0in 0in"><p><b>From:</b> Bo<br><b>Sent:</b> Monday<br><b>Subject:</b> Hi</p></div><p>OLD HISTORY</p>`,
			want: []string{"New text"},
			not:  []string{"OLD HISTORY"},
		},
		{
			name: "plain-text reply still stripped",
			text: "ok\n\nOn Mon, 5 May 2025 Bo <bo@example.com> wrote:\n> OLD HISTORY",
			want: []string{"ok"},
			not:  []string{"OLD HISTORY"},
		},
		{
			name:    "forward is still sanitized",
			subject: "FW: x",
			html: `<div>Begin forwarded message:</div><blockquote type="cite"><script>alert(1)</script>` +
				`<a href="javascript:alert(2)">click</a><img src="https://evil.example/x.png" alt="x">` +
				`<div style="display:none">HIDDEN</div><div class="gmail_quote" style="display: none">HIDDENQUOTE</div>` +
				`<a href="https://ok.example/">fine</a></blockquote>`,
			want: []string{"click", `<a href="https://ok.example/">fine</a>`},
			not:  []string{"script", "alert", "javascript:", "evil.example", "HIDDEN"},
		},
		{
			name:    "outlook desktop forward (subject only)",
			subject: "FW: Offer",
			html:    `<div>Please review</div>` + outlookSep + `<p>Original outlook body</p>`,
			want:    []string{"Please review", "Sent:", "Original outlook body"},
		},
		{
			name:    "outlook web forward (swedish VB:)",
			subject: "VB: Offert",
			html:    `<div>Se nedan</div><hr><div id="divRplyFwdMsg"><b>Från:</b> Bo<br><b>Skickat:</b> måndag<br><b>Ämne:</b> Offert</div><div>Original owa body</div>`,
			want:    []string{"Se nedan", "Original owa body"},
		},
		{
			name:    "outlook plain-text forward",
			subject: "Fw: Offer",
			text:    "fyi\n\n________________________________\nFrom: Bo <bo@example.com>\nSent: Monday\nSubject: Offer\n\nOriginal outlook text",
			want:    []string{"fyi", "Original outlook text"},
		},
		{
			name:    "outlook reply to a forward still stripped",
			subject: "RE: FW: Offer",
			html:    `<div>Agreed</div>` + outlookSep + `<p>OLD HISTORY</p>`,
			want:    []string{"Agreed"},
			not:     []string{"OLD HISTORY"},
		},
		{
			name:    "Re: Fwd: gmail reply still stripped",
			subject: "Re: Fwd: Offer",
			html:    `<div>ok</div><div class="gmail_quote"><div dir="ltr" class="gmail_attr">---------- Forwarded message ---------<br>From: X<br>Date: Y<br>Subject: Z</div>OLD HISTORY</div>`,
			want:    []string{"ok"},
			not:     []string{"OLD HISTORY"},
		},
		{
			name: "swedish apple reply to a forward, no subject prefix",
			html: `<div>Tack</div><div><br><blockquote type="cite">5 maj 2025 kl. 10:00 skrev Bo &lt;bo@example.com&gt;:<br><br></blockquote></div>` +
				`<blockquote type="cite"><div>Vidarebefordrat mejl:<br>OLD HISTORY</div></blockquote>`,
			want: []string{"Tack"},
			not:  []string{"OLD HISTORY"},
		},
		{
			name: "bare wrote/skrev in forwarder's note doesn't strip",
			html: `<div>Jag skrev till honom igår, and he wrote: nothing yet.</div><div>Begin forwarded message:</div>` +
				`<blockquote type="cite"><div>Original after note</div></blockquote>`,
			want: []string{"Jag skrev", "Original after note"},
		},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got := Rich(c.html, c.text, c.subject)
			for _, w := range c.want {
				if !strings.Contains(got, w) {
					t.Errorf("missing %q in %s", w, got)
				}
			}
			for _, n := range c.not {
				if strings.Contains(got, n) {
					t.Errorf("unexpected %q in %s", n, got)
				}
			}
		})
	}
}
