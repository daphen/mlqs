import QtQuick
import QtTest
import Quickshell
import "."
ShellRoot {
    id: test
    property int phase: 0
    property var conv: null
    MlqsWindow { id: mlqs; Item { TestEvent { id: input } } }
    function check(value, message) { if (!value) throw new Error(message) }
    function find(item, ok) {
        if (ok(item)) return item
        for (const child of item.children || []) {
            const hit = find(child, ok)
            if (hit) return hit
        }
        return null
    }
    Timer {
        interval: 250; repeat: true; running: true
        onTriggered: {
            if (test.phase === 0) {
                mlqs.contentItem.Window.window.requestActivate()
                Backend.openConv({ tid: "t1", subject: "Single", account: "gmail" })
                Backend.onEvent(JSON.stringify({ type: "conversation", id: "t1", messages: [
                    { id: "m1", from: { name: "A", email: "a@example.test" },
                      to: [{ email: "me@example.test" }, { email: "c@example.test" }], bodyRich: "hello there" }] }))
            } else if (test.phase === 1) {
                test.conv = test.find(mlqs.contentItem, i => i.replyDraft !== undefined && i.cursorMode !== undefined)
                test.check(test.conv && test.conv.cursorMode, "single message did not enter cursor mode")
                test.check(test.conv.replyAll, "reply-all default not on")
                input.keyClick(Qt.Key_A, Qt.NoModifier, 0)
            } else if (test.phase === 2) {
                test.check(!test.conv.replyAll && test.conv.cursorMode, "a did not toggle reply-all in cursor mode")
                input.keyClick(Qt.Key_A, Qt.NoModifier, 0)
            } else if (test.phase === 3) {
                test.check(test.conv.replyAll, "second a did not toggle reply-all back")
                console.log("PASS: a toggles reply-all in single-message cursor mode")
                Qt.quit()
            }
            test.phase++
        }
    }
}
