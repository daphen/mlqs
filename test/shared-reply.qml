import QtQuick
import QtTest
import Quickshell
import "."
ShellRoot {
    id: test
    property int phase: 0
    property var conv: null
    property var reply: null
    property var composer: null
    property var toasts: []
    MlqsWindow { id: mlqs; Item { TestEvent { id: input } } }
    Connections { target: Backend; function onToast(text) { test.toasts = test.toasts.concat([text]) } }
    function check(value, message) { if (!value) throw new Error(message) }
    function find(item, ok) {
        if (ok(item)) return item
        for (const child of item.children || []) {
            const hit = find(child, ok)
            if (hit) return hit
        }
        return null
    }
    function open(id) {
        Backend.openConv({ tid: id, subject: "Ticket", account: "work" })
        Backend.onEvent(JSON.stringify({ type: "conversation", id: id, messages: [
            { id: id + "-m1", from: { name: "Cust", email: "cust@example.test" },
              to: [{ email: "support@example.test" }], subject: "Ticket", bodyRich: "help" }] }))
    }
    Timer {
        interval: 250; repeat: true; running: true
        onTriggered: {
            if (test.phase === 0) {
                mlqs.contentItem.Window.window.requestActivate()
                test.open("personal-t1")
            } else if (test.phase === 1) {
                test.conv = test.find(mlqs.contentItem, i => i.replyDraft !== undefined && i.cursorMode !== undefined)
                test.reply = test.conv && test.find(test.conv, i => i.placeholderText !== undefined && i.cursorDelegate !== undefined)
                test.composer = test.find(mlqs.contentItem, i => i.forwardId !== undefined && i.replyToId !== undefined)
                test.check(test.conv && test.reply && test.composer, "conversation view, reply field or composer not found")
                test.check(!Backend.openConvShared, "personal thread flagged shared")
                test.reply.text = "draft typed earlier"
                test.open("shared:support@example.test:C1")
            } else if (test.phase === 2) {
                test.check(Backend.openConvShared, "shared thread not flagged")
                test.check(test.conv.cursorMode, "shared thread did not enter cursor mode")
                input.keyClick(Qt.Key_I, Qt.NoModifier, 0)
            } else if (test.phase === 3) {
                test.check(!test.conv.replyHasFocus, "i focused the reply field on a shared thread")
                input.keyClick(Qt.Key_R, Qt.NoModifier, 0)
            } else if (test.phase === 4) {
                test.check(!test.conv.replyHasFocus, "R focused the reply field on a shared thread")
                input.mouseClick(test.reply, 10, 5, Qt.LeftButton, Qt.NoModifier, 0)
            } else if (test.phase === 5) {
                test.check(!test.conv.replyHasFocus, "clicking focused the reply field on a shared thread")
                test.conv.sendReply()
                test.check(test.conv.replyDraft && test.reply.text === "draft typed earlier", "refused send lost the draft")
                test.check(!Backend.messages.some(m => m.local || m.sending), "refused send added a sending bubble")
                test.check(test.toasts.some(t => t.indexOf("shared mailbox") >= 0), "no refusal toast")
                if (test.conv.cursorMode) test.conv.cursorExit()
                input.keyClick(Qt.Key_F, Qt.ShiftModifier, 0)
            } else if (test.phase === 6) {
                test.check(test.composer.visible && test.composer.mode === "forward"
                           && test.composer.forwardId === "shared:support@example.test:C1-m1"
                           && test.composer.convId === "shared:support@example.test:C1", "Shift+F did not open a shared forward")
                test.composer.close()
                test.open("personal-t2")
            } else if (test.phase === 7) {
                test.check(!Backend.openConvShared, "personal thread flagged shared")
                input.keyClick(Qt.Key_I, Qt.NoModifier, 0)
            } else if (test.phase === 8) {
                test.check(test.conv.replyHasFocus, "i no longer focuses the reply field on a personal thread")
                console.log("PASS: shared threads refuse reply routes, keep the draft and still forward")
                Qt.quit()
            }
            test.phase++
        }
    }
}
