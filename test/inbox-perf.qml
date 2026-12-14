import QtQuick
import QtTest
import Quickshell
import Quickshell.Io
import "."

// Synthetic full-UI inbox perf: two fake accounts, 500 merged rows, real key
// router (j/k) and real wheel path (ScrollFeel). Prints one PERF line per run.
ShellRoot {
    id: test
    property int phase: 0
    property var list: null
    property var samples: []
    property double sent: 0
    property bool waiting: false
    property int step: 0
    property string mode: ""
    property int frames: 0
    property double cpu0: 0
    property double gui0: 0
    MlqsWindow { id: mlqs; Item { TestEvent { id: input } } }
    // whole-process CPU ticks (all threads) and GUI-thread ns, read before/after each run
    FileView { id: stat; path: "/proc/self/stat"; blockLoading: true }
    FileView { id: sched; path: "/proc/self/schedstat"; blockLoading: true }
    function cpuMs() { stat.reload(); stat.waitForJob(); const f = stat.text().split(") ")[1].split(" "); return (Number(f[11]) + Number(f[12])) * 10 }
    function guiMs() { sched.reload(); sched.waitForJob(); return Number(sched.text().split(" ")[0]) / 1e6 }
    function begin(mode) {
        test.mode = mode; test.samples = []; test.step = 0; test.frames = 0
        test.cpu0 = cpuMs(); test.gui0 = guiMs()
        test.fire()
    }
    function check(ok, message) { if (!ok) { console.log("FAIL: " + message); Qt.quit() } }
    function find(item, pred) {
        if (pred(item)) return item
        for (const child of item.children || []) { const hit = find(child, pred); if (hit) return hit }
        return null
    }
    function convs(acct, n) {
        const out = []
        const base = Date.parse("2026-10-20T12:00:00Z")
        for (let i = 0; i < n; i++) {
            const senders = [{ name: "Sender " + acct + " " + i, email: "s" + i + "@example.test" }]
            if (i % 4 === 0) senders.push({ name: "Colleague " + (i % 13), email: "c" + i + "@example.test" })
            if (i % 9 === 0) senders.push({ name: "Third Person", email: "t" + i + "@example.test" })
            out.push({ id: acct + "-" + i, subject: "Quarterly planning follow-up #" + i + " — budget &amp; timeline review",
                snippet: "Hi team,\nJust a quick note on the &quot;Q4&quot; plan &#39;draft&#39; &lt;v" + i + "&gt; — please look at the attached doc and leave comments before Friday so we can lock the numbers.",
                senders: senders, msgCount: 1 + (i % 5), date: new Date(base - (i * 2 + (acct === "work" ? 1 : 0)) * 3600000).toISOString(),
                unread: i % 3 === 0, starred: i % 17 === 0, folderIds: ["INBOX"] })
        }
        return out
    }
    function rowsMatch() {
        let seen = 0
        for (const row of test.list.contentItem.children) {
            if (!row.visible || row.tid === undefined || row.y + row.height < test.list.contentY || row.y > test.list.contentY + test.list.height) continue
            const m = Backend.convs.get(row.index)
            test.check(row.tid === m.tid && find(row, it => it.objectName === "mailSender").text === m.who, "row " + row.index + " shows stale data")
            test.check(find(row, it => it.objectName === "mailSelectionBox").visible === (row.index <= 3), "row " + row.index + " selection mark wrong")
            seen++
        }
        test.check(seen > 10, "no rows rendered")
    }
    function pct(a, p) { const s = a.slice().sort((x, y) => x - y); return s[Math.min(s.length - 1, Math.floor(s.length * p))] }
    function report(name, xs) {
        const mean = xs.reduce((a, b) => a + b, 0) / xs.length
        console.log("PERF " + name + " n=" + xs.length + " mean=" + mean.toFixed(2) + " p50=" + pct(xs, 0.5)
            + " p95=" + pct(xs, 0.95) + " max=" + pct(xs, 1) + " frames=" + test.frames
            + " cpu/step=" + ((cpuMs() - test.cpu0) / xs.length).toFixed(2) + " gui/step=" + ((guiMs() - test.gui0) / xs.length).toFixed(2))
    }
    // input → next presented frame, one input at a time
    function fire() {
        test.step++
        test.sent = Date.now()
        test.waiting = true
        const down = test.step <= 150
        if (test.mode === "keys") input.keyClick(down ? Qt.Key_J : Qt.Key_K, Qt.NoModifier, -1)
        else input.mouseWheel(mlqs.contentItem, 900, 500, Qt.NoButton, Qt.NoModifier, 0, down ? -120 : 120, -1)
    }
    Connections {
        target: mlqs.contentItem.Window.window
        function onFrameSwapped() {
            test.frames++
            if (!test.waiting) return
            test.waiting = false
            test.samples.push(Date.now() - test.sent)
            if (test.step === 150) {
                if (test.mode === "keys") test.check(test.list.currentIndex === 150, "j did not move 150 rows: " + test.list.currentIndex)
                else test.check(Math.abs(test.list.contentY - 150 * 75) < 1, "wheel distance changed: " + test.list.contentY)
            }
            if (test.step < 300) Qt.callLater(test.fire)
            else { test.report(test.mode, test.samples); test.phase++; driver.start() }
        }
    }
    Timer {
        id: driver
        interval: 300; running: true
        onTriggered: {
            if (test.phase === 0) {
                Backend.onEvent(JSON.stringify({ type: "workspaces", workspaces: [{ id: "home", name: "home" }, { id: "work", name: "work" }] }))
                Backend.selectUnified()
                for (const a of ["home", "work"]) {
                    Backend.onEvent(JSON.stringify({ type: "folders", account: a, folders: [{ id: "INBOX", name: "Inbox", role: "inbox", unread: 80 }] }))
                    Backend.onEvent(JSON.stringify({ type: "conversations", account: a, folder: "INBOX", items: test.convs(a, 250), next: "" }))
                }
                mlqs.pane = "index"
                mlqs.contentItem.Window.window.requestActivate()
                test.phase++; driver.start()
            } else if (test.phase === 1) {
                test.list = test.find(mlqs.contentItem, it => it instanceof ListView && it.model === Backend.convs)
                test.check(test.list && test.list.count === 500, "fixture rows missing")
                test.begin("keys")
            } else if (test.phase === 2) {
                test.check(test.list.currentIndex === 0, "k did not return to top")
                test.begin("wheel")
            } else if (test.phase === 3) {
                test.check(test.list.contentY <= 1, "wheel did not return to top")
                // recycled rows must show their own data and the visual range
                input.keyClick(Qt.Key_V, Qt.NoModifier, -1)
                for (let i = 0; i < 3; i++) input.keyClick(Qt.Key_J, Qt.NoModifier, -1)
                test.list.positionViewAtIndex(60, ListView.Beginning)
                test.phase++; driver.start()
            } else if (test.phase === 4) {
                test.rowsMatch(); test.list.positionViewAtBeginning()
                test.phase++; driver.start()
            } else {
                test.rowsMatch()
                test.check(test.list.currentIndex === 3 && mlqs.capturing, "visual range lost after scrolling")
                console.log("PASS: inbox perf run")
                Qt.quit()
            }
        }
    }
}
