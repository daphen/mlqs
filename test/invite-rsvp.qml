import QtQuick
import QtTest
import Quickshell
import "."

// Invite RSVP through the real window: .ics-only invites keep their chips and
// keys, Graph meetings RSVP by event id, cancelled ones offer nothing, all-day
// meetings show dates, and a narrow pane elides the summary, not the chips.
ShellRoot {
    id: test
    property int phase: 0
    property var conv: null
    property var sent: []
    MlqsWindow { id: mlqs; Item { TestEvent { id: input } } }
    function check(value, message) { if (!value) { Qt.quit(); throw new Error(message) } }
    function find(item, ok) {
        if (ok(item)) return item
        for (const child of item.children || []) {
            const hit = find(child, ok)
            if (hit) return hit
        }
        return null
    }
    function all(item, ok, out) {
        out = out || []
        if (ok(item)) out.push(item)
        for (const child of item.children || []) all(child, ok, out)
        return out
    }
    function chips() { return all(mlqs.contentItem, i => i.objectName === "rsvpChip" && i.visible) }
    function summary() { return find(mlqs.contentItem, i => i.objectName === "inviteSummary" && i.visible) }
    function rsvps() { return test.sent.filter(c => c.type === "rsvpmail") }
    function open(id, msg) {
        Backend.openConv({ tid: id, subject: "Invite " + id, account: "work" })
        Backend.onEvent(JSON.stringify({ type: "conversation", account: "work", id: id, messages: [Object.assign({
            id: id + "-m", from: { name: "Org", email: "org@example.test" },
            to: [{ email: "me@example.test" }], bodyRich: "agenda", hasInvite: true }, msg)] }))
    }
    function day(d) { return new Date(2026, 8, d).toISOString() }
    Timer {
        interval: 250; repeat: true; running: true
        onTriggered: {
            Backend.lastRecv = Date.now()
            const p = test.phase++
            if (p === 0) {
                mlqs.contentItem.Window.window.requestActivate()
                Backend.sock = { connected: true, destroy() {},
                    write(s) { for (const l of s.split("\n")) if (l) test.sent = test.sent.concat([JSON.parse(l)]) } }
                // Gmail/IMAP: the invite is only an .ics attachment, no meeting
                test.open("ics", { meeting: null, attachments: [{ id: "a1", name: "invite.ics", mime: "text/calendar" }] })
            } else if (p === 1) {
                test.conv = test.find(mlqs.contentItem, i => i.inviteMsg !== undefined && i.cursorMode !== undefined)
                test.check(test.chips().length === 3, ".ics invite shows " + test.chips().length + " RSVP chips")
                test.check(test.summary().text === "Invitation", "ics summary: " + test.summary().text)
                input.keyClick(Qt.Key_Y, Qt.ShiftModifier, 0)
            } else if (p === 2) {
                const r = test.rsvps()
                test.check(r.length === 1 && r[0].id === "ics-m" && r[0].event === "" && r[0].text === "accepted"
                    && r[0].conv === "ics", "⇧Y on .ics invite sent " + JSON.stringify(r))
                test.open("graph", { meeting: { eventId: "ev-1", start: "2026-09-01T11:00:00Z", end: "2026-09-01T12:30:00Z",
                    response: "needsAction", responseNeeded: true, conflictCount: 3, location: "Room 9" } })
            } else if (p === 3) {
                test.check(test.chips().length === 3, "graph invite chips: " + test.chips().length)
                test.check(/\(1h 30m\)  ·  3 conflicts  ·  Awaiting response$/.test(test.summary().text),
                    "graph summary: " + test.summary().text)
                const maybe = test.chips()[1]
                input.mouseClick(maybe, maybe.width / 2, maybe.height / 2, Qt.LeftButton, Qt.NoModifier, 0)
            } else if (p === 4) {
                input.keyClick(Qt.Key_N, Qt.NoModifier, 0)
            } else if (p === 5) {
                const r = test.rsvps().slice(1)
                test.check(r.length === 2 && r[0].event === "ev-1" && r[0].text === "tentative" && r[0].id === "graph-m"
                    && r[1].event === "ev-1" && r[1].text === "declined", "graph RSVPs " + JSON.stringify(r))
                // narrow pane: the summary elides, every chip stays inside the message column
                mlqs.contentItem.Window.window.width = 640
            } else if (p === 6) {
                const s = test.summary(), cs = test.chips(), last = cs[cs.length - 1]
                const right = last.mapToItem(s.parent, last.width, 0).x
                test.check(s.truncated, "narrow summary not elided (width " + s.width + ")")
                test.check(cs.length === 3 && right <= s.parent.width, "chip right edge " + right + " > message column " + s.parent.width)
                mlqs.contentItem.Window.window.width = 1480
                test.open("cancelled", { meeting: { eventId: "ev-2", start: "2026-09-01T11:00:00Z", end: "2026-09-01T12:00:00Z",
                    responseNeeded: true, cancelled: true } })
            } else if (p === 7) {
                test.check(test.chips().length === 0, "cancelled meeting shows chips")
                test.check(/Cancelled$/.test(test.summary().text), "cancelled summary: " + test.summary().text)
                input.keyClick(Qt.Key_N, Qt.NoModifier, 0)
            } else if (p === 8) {
                test.check(test.rsvps().length === 3, "n on cancelled meeting sent an RSVP")
                test.open("allday", { meeting: { eventId: "ev-3", allDay: true, start: test.day(1), end: test.day(2),
                    response: "accepted", responseNeeded: true } })
            } else if (p === 9) {
                test.check(test.summary().text === "Tue Sep 1, all day  ·  Accepted", "one-day summary: " + test.summary().text)
                test.open("multiday", { meeting: { eventId: "ev-4", allDay: true, start: test.day(1), end: test.day(4),
                    responseNeeded: false } })
            } else if (p === 10) {
                test.check(test.summary().text === "Tue Sep 1 – Thu Sep 3 (3 days)  ·  No response requested",
                    "multi-day summary: " + test.summary().text)
                test.check(test.chips().length === 0, "no-response-requested meeting shows chips")
                // shared mailbox: its meeting isn't on the user's calendar, so no RSVP and no jump
                test.open("shared:support@example.test:C9", { meeting: { eventId: "ev-5", iCalUid: "uid-5",
                    start: "2026-09-01T11:00:00Z", end: "2026-09-01T12:00:00Z", response: "needsAction", responseNeeded: true } })
            } else if (p === 11) {
                test.check(test.chips().length === 0, "shared invite shows " + test.chips().length + " RSVP chips")
                test.check(!test.find(mlqs.contentItem, i => i.text === "Show in calendar" && i.visible), "shared invite offers Show in calendar")
                input.keyClick(Qt.Key_Y, Qt.ShiftModifier, 0)
                input.keyClick(Qt.Key_N, Qt.NoModifier, 0)
                input.keyClick(Qt.Key_C, Qt.NoModifier, 0)
            } else if (p === 12) {
                test.check(test.rsvps().length === 3, "shared invite sent " + JSON.stringify(test.rsvps().slice(3)))
                test.check(Backend.currentFolderId !== "__calendar", "c on a shared invite jumped to the personal calendar")
                console.log("PASS: invite RSVP for .ics and Graph meetings, cancelled/all-day/narrow pane/shared mailbox (TZ " + (Quickshell.env("TZ") || "local") + ")")
                Qt.quit()
            }
        }
    }
}
