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
    function activate() { mlqs.contentItem.Window.window.requestActivate() }
    function leave() { outside.visible = true; outside.requestActivate() }
    Timer {
        interval: 250; repeat: true; running: true
        onTriggered: {
            if (test.phase === 0) {
                test.check(Quickshell.env("MLQS_HIDE_ON_BLUR") === "0", "run with MLQS_HIDE_ON_BLUR=0")
                mlqs.pane = "sidebar"
                test.activate()
            } else if (test.phase === 1) {
                test.check(mlqs.contentItem.Window.window.active, "MLQS did not activate")
                test.leave()
            } else if (test.phase === 2) {
                test.check(outside.active && mlqs.visible, "opt-out still hid MLQS on blur")
                Backend.summonRequested()
                test.activate()
            } else if (test.phase === 3) {
                test.check(mlqs.visible && mlqs.contentItem.Window.window.active, "summon did not refocus MLQS")
                test.check(mlqs.pane === "sidebar", "summon reset navigation state")
                input.keyClick(Qt.Key_Q, Qt.NoModifier, 0)
            } else if (test.phase === 4) {
                test.check(!mlqs.visible, "q did not hide with opt-out set")
                Backend.summonRequested()
            } else if (test.phase === 5) {
                test.check(mlqs.visible, "q hide could not warm summon")
                Backend.dismissRequested()
            } else if (test.phase === 6) {
                test.check(!mlqs.visible, "dismiss did not hide with opt-out set")
                Backend.summonRequested()
                test.activate()
            } else if (test.phase === 7) {
                input.keyClick(Qt.Key_N, Qt.NoModifier, 0)
                for (const c of "kept@draft.test") input.keyClickChar(c, Qt.NoModifier, 0)
                test.leave()
            } else if (test.phase === 8) {
                test.check(outside.active && mlqs.visible, "opt-out hid an open composer")
                test.check(test.hasText("kept@draft.test"), "blur lost composer draft")
                console.log("PASS: MLQS_HIDE_ON_BLUR=0 keeps MLQS mapped on blur; summon, q, dismiss and drafts still work")
                Qt.quit()
            }
            test.phase++
        }
    }
}
