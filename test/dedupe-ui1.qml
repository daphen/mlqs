import QtQuick
import QtTest
import Quickshell
import "."
ShellRoot {
    id: test
    property int phase: 0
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
    function hasDraft() { return !!find(mlqs.contentItem, i => i.text === "warm@draft.test" && i.cursorPosition !== undefined) }
    Timer {
        interval: 250; repeat: true; running: true
        onTriggered: {
            if (test.phase === 0) {
                test.check(Backend.sock && Backend.sock.connected, "UI not connected to daemon")
                mlqs.contentItem.Window.window.requestActivate()
            } else if (test.phase === 1) {
                input.keyClick(Qt.Key_N, Qt.NoModifier, 0)
                for (const c of "warm@draft.test") input.keyClickChar(c, Qt.NoModifier, 0)
            } else if (test.phase === 2) {
                test.check(test.hasDraft(), "composer did not take the draft")
                mlqs.hideWarm()
                console.log("READY")
            } else if (test.phase === 3) {
                if (!mlqs.visible) return   // waiting for the second launch
                test.check(test.hasDraft(), "warm UI lost the draft")
                console.log("PASS: second launch summoned the warm UI with its draft")
                Qt.quit()
            }
            test.phase++
        }
    }
}
