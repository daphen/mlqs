import QtQuick
import QtTest
import Quickshell
import QsLib
import "."

// Recycled inbox rows: the first frame after a hovered/selected/cursor row is
// pooled and reused must paint every row in ITS OWN state colour.
ShellRoot {
    id: test
    property int phase: 0
    property var list: null
    property bool armed: false
    property string where: ""
    property var bad: []
    MlqsWindow { id: mlqs; Item { TestEvent { id: input } } }
    function check(ok, message) { if (!ok) { Qt.quit(); throw new Error(message) } }
    function find(item, pred) {
        if (pred(item)) return item
        for (const child of item.children || []) { const hit = find(child, pred); if (hit) return hit }
        return null
    }
    function convs(acct, n) {
        const out = []
        for (let i = 0; i < n; i++)
            out.push({ id: acct + "-" + i, subject: "Subject " + i, snippet: "Preview " + i,
                senders: [{ name: "Sender " + i, email: "s" + i + "@example.test" }],
                date: new Date(Date.parse("2026-10-20T12:00:00Z") - i * 3600000).toISOString(),
                unread: i % 3 === 0, starred: i % 17 === 0, folderIds: ["INBOX"] })
        return out
    }
    // TabFace's colour target for the row's own state
    function target(f) {
        return Qt.tint(f.base, f.lightMode ? (f.hovered ? Theme.itemHover : Theme.surface)
            : f.selected ? Qt.rgba(1, 1, 1, 0.10) : f.cursor ? Qt.rgba(1, 1, 1, 0.14)
            : f.hovered ? Qt.rgba(1, 1, 1, 0.07) : Qt.alpha(f.ink, 0.045))
    }
    function near(a, b) { return Math.abs(a.r - b.r) + Math.abs(a.g - b.g) + Math.abs(a.b - b.b) < 0.004 }
    // firstFrame: the row newly under the pointer fades in its hover (as before recycling)
    function audit(label, firstFrame) {
        const out = []
        let seen = 0
        for (const row of test.list.contentItem.children) {
            if (!row.visible || row.tid === undefined || row.y + row.height < test.list.contentY
                    || row.y > test.list.contentY + test.list.height) continue
            const f = find(row, it => it.objectName === "mailRowFace")
            const frame = find(row, it => it.objectName === "tabFaceFrame")
            const key = find(row, it => it.objectName === "tabFaceKey")
            const raised = row.sel || (row.cursor && mlqs.pane === "index")
            if (f.selected !== row.sel || frame.visible !== (!f.lightMode && raised) || key.visible !== (f.lightMode && raised))
                out.push(label + " row " + row.index + " wrong state/frame")
            else if (!(firstFrame && f.hovered) && !near(f.color, target(f)))
                out.push(label + " row " + row.index + " colour " + f.color + " != " + target(f)
                    + " (sel=" + f.selected + " cur=" + f.cursor + " hov=" + f.hovered + ")")
            seen++
        }
        test.check(seen > 10, "no rows rendered")
        return out
    }
    Connections {
        target: mlqs.contentItem.Window.window
        function onFrameSwapped() {
            if (!test.armed) return
            test.armed = false
            test.bad = test.bad.concat(test.audit(test.where + " first frame", true))
        }
    }
    function jump(where, index) {
        test.where = where
        if (index < 0) test.list.positionViewAtBeginning()
        else test.list.positionViewAtIndex(index, ListView.Beginning)
        test.armed = true
    }
    Timer {
        id: driver
        interval: 400; running: true; repeat: true
        onTriggered: {
            const mode = test.phase < 6 ? "dark" : "light"
            switch (test.phase % 6) {
            case 0:
                Theme.mode = mode
                if (test.phase === 0) {
                    Backend.onEvent(JSON.stringify({ type: "workspaces", workspaces: [{ id: "home", name: "home" }, { id: "work", name: "work" }] }))
                    Backend.selectUnified()
                    for (const a of ["home", "work"]) {
                        Backend.onEvent(JSON.stringify({ type: "folders", account: a, folders: [{ id: "INBOX", name: "Inbox", role: "inbox" }] }))
                        Backend.onEvent(JSON.stringify({ type: "conversations", account: a, folder: "INBOX", items: test.convs(a, 250), next: "" }))
                    }
                    mlqs.pane = "index"
                }
                break
            case 1:
                test.list = test.find(mlqs.contentItem, it => it instanceof ListView && it.model === Backend.convs)
                test.check(test.list && test.list.count === 500, "fixture rows missing")
                // visual range 2..4 (cursor on 4), pointer hovering row 6
                input.keyClick(Qt.Key_G, Qt.NoModifier, -1); input.keyClick(Qt.Key_G, Qt.NoModifier, -1)
                input.keyClick(Qt.Key_J, Qt.NoModifier, -1); input.keyClick(Qt.Key_J, Qt.NoModifier, -1)
                input.keyClick(Qt.Key_V, Qt.NoModifier, -1)
                input.keyClick(Qt.Key_J, Qt.NoModifier, -1); input.keyClick(Qt.Key_J, Qt.NoModifier, -1)
                const r6 = test.list.mapToItem(mlqs.contentItem, test.list.width / 2, 6 * 64 + 32 - test.list.contentY)
                input.mouseMove(mlqs.contentItem, r6.x, r6.y, -1, Qt.NoButton, Qt.NoModifier)
                break
            case 2: {
                const settled = test.audit(mode + " settled")
                test.check(settled.length === 0, settled.join("; "))
                const faces = [2, 4, 6].map(i => test.find(test.list.itemAtIndex(i), it => it.objectName === "mailRowFace"))
                test.check(faces[0].selected && faces[1].cursor && faces[2].hovered, mode + " fixture states not set")
                // rows 2/4/6 scroll out, get pooled, and come back as other rows
                test.jump(mode + " scrolled away", 80)
                break
            }
            case 3:
                test.bad = test.bad.concat(test.audit(mode + " away settled"))
                test.jump(mode + " scrolled back", -1)
                break
            case 4:
                test.bad = test.bad.concat(test.audit(mode + " back settled"))
                input.keyClick(Qt.Key_Escape, Qt.NoModifier, -1)
                break
            case 5: {
                // live rows keep the cursor fade
                input.keyClick(Qt.Key_J, Qt.NoModifier, -1)
                const f = test.find(test.list.itemAtIndex(test.list.currentIndex), it => it.objectName === "mailRowFace")
                test.check(f.cursor && (f.lightMode || !test.near(f.color, test.target(f))), mode + " cursor fade lost")
                if (test.phase === 11) {
                    test.check(test.bad.length === 0, test.bad.join("; "))
                    console.log("PASS: recycled rows paint their own hover/selection/cursor colour on the first frame, dark and light")
                    Qt.quit()
                }
                break
            }
            }
            test.phase++
        }
    }
}
