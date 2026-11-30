import QtQuick
import QtTest
import Quickshell
import Quickshell.Io
import "."
ShellRoot {
    id: test
    property int phase: 0
    property int ticks: 0
    MlqsWindow { id: mlqs; width: 520; Item { TestEvent { id: input } } }
    FileView {
        id: authLog
        path: Quickshell.env("PATH").split(":")[0] + "/mlqs.log"
        blockAllReads: true
    }
    function check(ok, message) { if (!ok) { Qt.quit(); throw new Error(message) } }
    function feed(event) { Backend.onEvent(JSON.stringify(event)) }
    function find(item, name) {
        if (item.objectName === name) return item
        for (const c of item.children) { const f = find(c, name); if (f) return f }
        return null
    }
    function key(k) { input.keyClick(k, Qt.NoModifier, 0) }
    function logLines() { authLog.reload(); return authLog.text().split("\n").filter(l => l !== "").length }
    function row(id) { return {id:id, subject:id, date:"2026-10-19T12:00:00Z", senders:[], unread:true, folderIds:["INBOX"]} }
    Timer {
        interval:100; running:true; repeat:true
        onTriggered: {
            test.check(++test.ticks < 120, "timed out in phase " + test.phase)
            const root = mlqs.contentItem
            const banner = test.find(root, "authBanner")
            const text = test.find(root, "authBannerText")
            const signIn = test.find(root, "authSignIn")
            const dismiss = test.find(root, "authDismiss")
            const focused = () => root.Window.activeFocusItem
            if (test.phase === 0) {
                // cold start: no cached folders, and the live folder list hits an expired session
                test.feed({type:"workspaces",workspaces:[{id:"work",name:"work"}]})
                Backend.selectAccount("work")
                test.check(!banner.visible, "prompt before any failure")
                test.feed({type:"authRequired",account:"work",operation:"folders",id:""})
                test.check(!Backend.loadingConvs, "cold-start folder failure keeps loading")
                test.check(banner.visible && text.text === "Your Work session expired.", "no sign-in prompt for folder failure: " + text.text)
                const actions = signIn.parent
                test.check(text.x + text.width <= actions.x && text.truncated, "banner text overlaps its buttons")
                test.feed({type:"authRequired",account:"work",operation:"markread",id:"w1"})
                test.check(!Backend.authWaiting, "unrelated failure started a sign-in")
                root.Window.window.requestActivate()
            } else if (test.phase === 1) {
                if (!root.Window.window.active) return
                test.key(Qt.Key_Tab)
                test.check(signIn.activeFocus, "Tab does not reach Sign in again, focus on " + focused())
                test.key(Qt.Key_Return)
            } else if (test.phase === 2) {
                if (!Backend.authWaiting) return
                test.check(text.text.indexOf("Waiting for sign-in") === 0 && signIn.text === "Cancel", "no waiting feedback: " + text.text)
                test.check(signIn.activeFocus, "focus lost while waiting")
            } else if (test.phase === 3) {
                if (Backend.authWaiting) return
                test.check(banner.visible && text.text === "Sign-in was not completed." && test.logLines() === 1, "no failure feedback: " + text.text)
                test.check(signIn.activeFocus && signIn.text === "Sign in again", "failed sign-in lost the retry button")
                test.key(Qt.Key_Space)
            } else if (test.phase === 4) {
                if (Backend.authRequiredAccount !== "") return
                test.check(!banner.visible && test.logLines() === 2, "prompt stays after sign-in")
                test.check(focused() !== null && focused() !== signIn && focused() !== dismiss, "focus not handed back after sign-in")
                test.feed({type:"folders",account:"work",folders:[{id:"INBOX",name:"Inbox",role:"inbox"}]})
                test.check(Backend.loadingConvs, "inbox not requested after folders arrive")
                test.feed({type:"conversations",account:"work",folder:"INBOX",items:[test.row("w1"),test.row("w2")]})
                test.check(Backend.convs.count === 2 && !Backend.loadingConvs, "retried inbox did not render")
                // inbox expiry: Tab to Dismiss, Enter
                test.feed({type:"authRequired",account:"work",operation:"conversations",id:""})
                test.check(banner.visible && !Backend.loadingConvs, "inbox expiry not shown")
                test.key(Qt.Key_Tab); test.key(Qt.Key_Tab)
                test.check(dismiss.activeFocus, "Tab does not reach Dismiss, focus on " + focused())
                test.key(Qt.Key_Return)
                test.check(!banner.visible && Backend.convs.count === 2, "Enter on Dismiss did not clear the prompt or dropped rows")
                test.check(focused() !== dismiss && focused() !== null, "focus not handed back after dismiss")
                // start a sign-in, then cancel it with Escape
                test.feed({type:"authRequired",account:"work",operation:"conversations",id:""})
                test.key(Qt.Key_Tab); test.key(Qt.Key_Enter)
            } else if (test.phase === 5) {
                if (!Backend.authWaiting) return
                test.key(Qt.Key_Escape)
                test.check(!banner.visible, "Escape did not cancel the sign-in")
                test.check(focused() !== signIn && focused() !== null, "focus not handed back after cancel")
            } else if (test.phase === 6) {
                if (test.ticks % 15 !== 0) return   // let the killed process report its exit
                test.check(!Backend.authWaiting && test.logLines() === 3 && !banner.visible && Backend.convs.count === 2 && !Backend.loadingConvs,
                           "cancelled sign-in reloaded or re-prompted")
                console.log("PASS: folder/inbox auth prompt, Tab/Enter/Space/Escape, waiting/failure feedback, retry after sign-in, dismiss, cancel")
                Qt.quit()
            }
            test.phase++
        }
    }
}
