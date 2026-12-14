import QtQuick
import QtTest
import Quickshell
import "."

// Invite → calendar → details through the real window: c and the chip jump to
// the matching event (even with no RSVP), mail-only accounts are skipped, and
// Enter/o open the in-app details instead of the browser. Past
// invites toast instead of jumping.
ShellRoot {
    id: test
    property int phase: 0
    property var cal: null
    property var sent: []
    property var toasts: []
    Connections { target: Backend; function onToast(text) { test.toasts = test.toasts.concat([text]) } }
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
    function modal() { return test.find(mlqs.contentItem, i => i.showEvent !== undefined) }
    function sentOf(type) { return test.sent.filter(c => c.type === type) }
    function at(days, hour) { const d = new Date(); d.setHours(hour, 0, 0, 0); d.setDate(d.getDate() + days); return d.toISOString() }
    function open(id, meeting) {
        Backend.openConv({ tid: id, subject: "Invite " + id, account: "work" })
        Backend.onEvent(JSON.stringify({ type: "conversation", account: "work", id: id, messages: [{
            id: id + "-m", from: { name: "Org", email: "org@example.test" }, to: [{ email: "me@example.test" }],
            bodyRich: "agenda", hasInvite: true, meeting: meeting }] }))
    }
    function agenda(events) { Backend.onEvent(JSON.stringify({ type: "agenda", account: "work", events: events })) }
    function ev(id, uid, days) {
        return { id: id, calId: "primary", iCalUid: uid, title: "Event " + id, start: test.at(days, 10), end: test.at(days, 11),
            htmlLink: "https://calendar.example.test/" + id, meetLink: "https://meet.example.test/" + id }
    }
    Timer {
        interval: 250; repeat: true; running: true
        onTriggered: {
            Backend.lastRecv = Date.now()
            const p = test.phase++
            if (p === 0) {
                mlqs.contentItem.Window.window.requestActivate()
                Backend.sock = { connected: true, destroy() {},
                    write(s) { for (const l of s.split("\n")) if (l) test.sent = test.sent.concat([JSON.parse(l)]) } }
                Backend.onEvent(JSON.stringify({ type: "workspaces", workspaces: [
                    { id: "work", name: "work", vendor: "outlook", email: "w@example.test", calendar: true },
                    { id: "spam", name: "spam", vendor: "imap", email: "s@example.test", calendar: false }] }))
                test.open("graph", { eventId: "ev-1", iCalUid: "uid-1", start: test.at(20, 10), end: test.at(20, 11),
                    response: "needsAction", responseNeeded: true })
            } else if (p === 1) {
                test.sent = []
                input.keyClick(Qt.Key_C, Qt.NoModifier, 0)
            } else if (p === 2) {
                const ag = test.sentOf("agenda")
                test.check(Backend.currentFolderId === "__calendar", "c did not open the calendar")
                test.check(ag.length === 1 && ag[0].account === "work" && ag[0].text === "31",
                    "agenda requests " + JSON.stringify(ag) + " (mail-only account must be skipped, span must reach day 20)")
                test.check(test.sentOf("calendars").every(c => c.account === "work"), "calendars asked of mail-only account")
                test.check(test.sentOf("rsvpmail").length === 0, "c sent an RSVP")
                test.agenda([test.ev("other-1", "x", 1), test.ev("other-2", "y", 5), test.ev("ev-1", "uid-1", 20), test.ev("other-3", "z", 25)])
            } else if (p === 3) {
                test.cal = test.find(mlqs.contentItem, i => i.eventDetailsRequested !== undefined && i.current !== undefined)
                const cur = test.cal.current()
                test.check(cur && cur.eid === "ev-1", "targeted row " + (cur ? cur.eid : "none"))
                input.keyClick(Qt.Key_Return, Qt.NoModifier, 0)
            } else if (p === 4) {
                const m = test.modal()
                test.check(m.open && m.ev && m.ev.eid === "ev-1", "Enter did not open details for ev-1")
                m.close()
            } else if (p === 5) {
                input.keyClick(Qt.Key_O, Qt.NoModifier, 0)
            } else if (p === 6) {
                test.check(test.modal().open && test.modal().ev.eid === "ev-1", "o did not open details")
                test.modal().close()
                // matched by iCalUID only; a cancelled meeting has no RSVP but still jumps via the chip
                test.open("cancelled", { eventId: "", iCalUid: "uid-2", start: test.at(3, 10), end: test.at(3, 11),
                    responseNeeded: true, cancelled: true })
            } else if (p === 7) {
                const chip = test.find(mlqs.contentItem, i => i.text === "Show in calendar" && i.visible)
                test.check(chip, "no Show in calendar chip on cancelled meeting")
                test.sent = []
                input.mouseClick(chip, chip.width / 2, chip.height / 2, Qt.LeftButton, Qt.NoModifier, 0)
            } else if (p === 8) {
                test.check(Backend.currentFolderId === "__calendar" && test.sentOf("agenda").length === 1, "chip did not open the calendar")
                test.agenda([test.ev("a", "q", 1), test.ev("cancel-copy", "uid-2", 3)])
            } else if (p === 9) {
                test.check(test.cal.current().eid === "cancel-copy", "iCalUID match selected " + test.cal.current().eid)
                test.open("info", { eventId: "ev-5", start: test.at(2, 10), end: test.at(2, 11), responseNeeded: false })
            } else if (p === 10) {
                test.sent = []
                input.keyClick(Qt.Key_C, Qt.NoModifier, 0)
            } else if (p === 11) {
                test.check(test.sentOf("agenda").length === 1, "c ignored on a no-response-requested invite")
                // a past meeting is outside the forward-only agenda: say so instead of a silent empty jump
                test.open("past", { eventId: "ev-6", start: test.at(-30, 10), end: test.at(-30, 11), responseNeeded: false })
            } else if (p === 12) {
                test.sent = []; test.toasts = []
                input.keyClick(Qt.Key_C, Qt.NoModifier, 0)
            } else if (p === 13) {
                test.check(test.sentOf("agenda").length === 0 && Backend.openConvId === "past",
                    "c on a past invite left the conversation: " + JSON.stringify(test.sent))
                test.check(test.toasts.some(t => t.indexOf("passed") >= 0), "no feedback for a past invite: " + test.toasts)
                // only mail-only accounts: no agenda requests, and no endless loading
                Backend.onEvent(JSON.stringify({ type: "workspaces", workspaces: [
                    { id: "spam", name: "spam", vendor: "imap", email: "s@example.test", calendar: false }] }))
                test.sent = []
                Backend.selectCalendar()
            } else if (p === 14) {
                test.check(test.sentOf("agenda").length === 0 && test.sentOf("calendars").length === 0,
                    "mail-only account asked for a calendar: " + JSON.stringify(test.sent))
                test.check(!Backend.loadingAgenda, "agenda stuck loading with no calendar accounts")
                console.log("PASS: c/chip jump to the matching event (id or iCalUID, with or without RSVP), Enter/o show details, past invites refused, mail-only accounts skipped")
                Qt.quit()
            }
        }
    }
}
