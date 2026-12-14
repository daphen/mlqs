import QtQuick
import QtTest
import Quickshell
import "."
ShellRoot {
    id: test
    property int phase: 0
    MlqsWindow { id: mlqs; Item { TestEvent { id: input } } }
    Window { id: outside; visible: false; width: 100; height: 100 }
    function check(value, message) { if (!value) throw new Error(message) }
    function find(item, ok) {
        if (ok(item)) return item
        for (const child of item.children || []) {
            const hit = find(child, ok)
            if (hit) return hit
        }
        return null
    }
    function hasText(t) { return !!find(mlqs.contentItem, i => i.text === t && i.cursorPosition !== undefined) }
    function type(s) { for (const c of s) input.keyClickChar(c, Qt.NoModifier, 0) }
    function activate() { mlqs.contentItem.Window.window.requestActivate() }
    function leave() { outside.visible = true; outside.requestActivate() }
    Timer {
        interval: 250; repeat: true; running: true
        onTriggered: {
            if (test.phase === 0) {
                test.activate()
            } else if (test.phase === 1) {
                input.keyClick(Qt.Key_N, Qt.NoModifier, 0)
                test.type("half@written.test")
            } else if (test.phase === 2) {
                test.check(test.hasText("half@written.test"), "composer did not take input")
                test.leave()
            } else if (test.phase === 3) {
                test.check(outside.active && mlqs.visible, "blur hid an open composer")
                test.check(test.hasText("half@written.test"), "blur lost composer content")
                test.activate()
            } else if (test.phase === 4) {
                input.keyClick(Qt.Key_Escape, Qt.NoModifier, 0)   // to composer nav
                input.keyClick(Qt.Key_Escape, Qt.NoModifier, 0)   // close
            } else if (test.phase === 5) {
                test.leave()
            } else if (test.phase === 6) {
                test.check(!mlqs.visible, "closed composer still blocks blur hide")
                Backend.openConv({ tid: "t1", subject: "Thread", account: "gmail" })
                Backend.onEvent(JSON.stringify({ type: "conversation", id: "t1", messages: [
                    { id: "m1", from: { name: "A", email: "a@example.test" }, to: [], body: "one" },
                    { id: "m2", from: { name: "B", email: "b@example.test" }, to: [], body: "two" }] }))
                Backend.summonRequested()
                test.activate()
            } else if (test.phase === 7) {
                test.check(mlqs.visible && Backend.messages.length === 2, "thread did not open")
                input.keyClick(Qt.Key_I, Qt.NoModifier, 0)
                test.type("draft reply")
                input.keyClick(Qt.Key_Escape, Qt.NoModifier, 0)
            } else if (test.phase === 8) {
                test.check(test.hasText("draft reply"), "inline reply did not take input")
                test.leave()
            } else if (test.phase === 9) {
                test.check(outside.active && mlqs.visible, "blur hid an unsent inline reply")
                console.log("PASS: composer and inline reply drafts keep the window mapped on blur; empty state still warm-hides")
                Qt.quit()
            }
            test.phase++
        }
    }
}
