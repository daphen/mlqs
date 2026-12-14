import QtQuick
import QtTest
import Quickshell
import "."
ShellRoot {
    id: test
    property int phase: 0
    FloatingWindow {
        id: win
        implicitWidth: 1200; implicitHeight: 800
        color: "black"
        Item {
            id: viewport
            width: 1200; height: 800
            EventModal { id: em; TestEvent { id: input } }
        }
    }
    function check(value, message) { if (!value) throw new Error(message) }
    function people(n, status) {
        const out = []
        for (let i = 0; i < n; i++) out.push({ name: status + i, email: status + i + "@x", status: status })
        return out
    }
    function ev(list) {
        return { title: "t", dayKey: "d", timeStr: "s", location: "", organizer: "", meetLink: "",
                 htmlLink: "", description: "", attendeesJson: list.length ? JSON.stringify(list) : "" }
    }
    function find(item, text) {
        if (item.text === text) return item
        for (let i = 0; i < item.children.length; i++) { const f = find(item.children[i], text); if (f) return f }
        return null
    }
    function footerA() { return find(em, "a") }
    function more() {
        for (const t of ["show fewer"].concat([...Array(20).keys()].map(n => "+" + n + " more"))) {
            const f = find(em, t); if (f) return f
        }
        return null
    }
    function pressA() { input.keyClick(Qt.Key_A, Qt.NoModifier, 0) }
    // [attendees, expected preview, truncated]
    readonly property var cases: [
        [[], 0, false],
        [people(5, "accepted"), 5, false],
        [people(10, "accepted"), 10, false],
        [people(11, "accepted"), 10, true],
        [people(7, "needsAction"), 7, false],
        [people(12, "needsAction"), 10, true],
        [people(3, "accepted").concat(people(2, "declined"), people(2, "tentative"), people(1, "needsAction")), 3, true],
    ]
    property int ci: 0
    function expectCollapsed(c, label) {
        check(em.visibleAttendees.length === c[1], label + ": preview " + em.visibleAttendees.length + " != " + c[1])
        check(em.attendeesTruncated === c[2], label + ": truncated flag")
        const a = footerA()
        check(a && a.visible === c[2], label + ": footer a visible should be " + c[2])
        const m = more()
        check(c[2] ? (m && m.visible) : (!m || !m.visible), label + ": +N more visibility")
    }
    Timer {
        interval: 150; repeat: true; running: true
        onTriggered: {
            const c = test.cases[test.ci]
            const label = "case " + test.ci
            if (test.phase === 0) {
                em.showEvent(test.ev(c[0]))
                win.contentItem.Window.window.requestActivate()
            } else if (test.phase === 1) {
                test.check(em.panelWidth === 900, label + ": panel " + em.panelWidth)
                test.check(em.maxHeightFrac === 0.60, "max height frac")
                test.expectCollapsed(c, label)
                test.pressA()
            } else if (test.phase === 2) {
                test.check(em.open, label + ": a closed the modal")
                if (!c[2]) {
                    test.check(!em.attendeesExpanded, label + ": a toggled with nothing hidden")
                    test.expectCollapsed(c, label + " after a")
                    test.phase = -1; test.ci++
                } else {
                    test.check(em.attendeesExpanded && em.visibleAttendees.length === c[0].length, label + ": a did not expand")
                    test.check(test.find(em, "collapse attendees").visible, label + ": collapse hint")
                    const m = test.more()
                    test.check(m && m.text === "show fewer", label + ": show fewer link")
                    input.mouseClick(m, 2, m.height / 2, Qt.LeftButton, Qt.NoModifier, 0)
                }
            } else if (test.phase === 3) {
                test.check(!em.attendeesExpanded, label + ": click did not collapse")
                const m = test.more()
                input.mouseClick(m, 2, m.height / 2, Qt.LeftButton, Qt.NoModifier, 0)
            } else if (test.phase === 4) {
                test.check(em.attendeesExpanded, label + ": click did not expand")
                em.showEvent(test.ev(c[0]))
            } else if (test.phase === 5) {
                test.check(!em.attendeesExpanded, label + ": expanded state survived showEvent")
                test.expectCollapsed(c, label + " reshown")
                test.phase = -1; test.ci++
            } else if (test.phase === 10) {
                em.showEvent(test.ev(test.people(11, "accepted")))
                viewport.width = 600
            } else if (test.phase === 11) {
                test.check(em.panelWidth === 500, "narrow panel " + em.panelWidth)
                test.check(test.find(em, "+1 more").visible, "narrow viewport lost the more link")
                const flow = test.find(em, "accepted0").parent.parent
                test.check(flow.height > 18 && flow.width <= 452, "narrow attendees did not wrap: " + flow.width + "x" + flow.height)
                console.log("PASS: attendee preview 0/5/10/11, needsAction fallback, mixed statuses, a/click toggle only when truncated, reset on showEvent, narrow viewport")
                Qt.quit()
            }
            if (test.phase === -1 && test.ci >= test.cases.length) test.phase = 10
            else test.phase++
        }
    }
}
