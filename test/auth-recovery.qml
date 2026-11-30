import QtQuick
import Quickshell
import Quickshell.Io
import "."
ShellRoot {
    id: test
    property int phase: 0
    property int ticks: 0
    function check(ok, message) { if (!ok) { Qt.quit(); throw new Error(message) } }
    function feed(event) { Backend.onEvent(JSON.stringify(event)) }
    function find(item, name) {
        if (item.objectName === name) return item
        for (const c of item.children) { const f = find(c, name); if (f) return f }
        return null
    }
    function row(id) { return {id:id, subject:id, date:"2026-10-19T12:00:00Z", senders:[], unread:true, folderIds:["INBOX"]} }
    FileView {
        id: authLog
        path: Quickshell.env("PATH").split(":")[0] + "/mlqs.log"
        blockLoading: true
    }
    FloatingWindow {
        visible:true; width:600; height:600
        MailIndex { id: index; anchors.fill:parent }
    }
    Timer {
        interval:100; running:true; repeat:true
        onTriggered: {
            test.check(++test.ticks < 80, "timed out in phase " + test.phase)
            const banner = test.find(index, "authBanner")
            const text = test.find(index, "authBannerText")
            if (test.phase === 0) {
                test.feed({type:"workspaces",workspaces:[{id:"work",name:"work"}]})
                Backend.selectAccount("work")
                test.feed({type:"folders",account:"work",folders:[{id:"INBOX",name:"Inbox",role:"inbox"}]})
                test.feed({type:"conversations",account:"work",folder:"INBOX",items:[test.row("w1")],cached:true})
                test.check(!banner.visible, "prompt before any failure")
                test.feed({type:"authRequired",account:"work",operation:"conversations",id:""})
                test.check(!Backend.loadingConvs, "expired inbox keeps loading")
                test.check(banner.visible && text.text === "Your Work session expired.", "no account-specific sign-in prompt: " + text.text)
                test.feed({type:"authRequired",account:"work",operation:"markread",id:"w1"})
                test.check(Backend.authRequiredAccount === "work" && !Backend.authWaiting, "unrelated failure changed the prompt")
                Backend.startReauth()
            } else if (test.phase === 1) {
                if (!Backend.authWaiting) return
                test.check(text.text.indexOf("Waiting for sign-in") === 0, "no waiting feedback: " + text.text)
                Backend.startReauth()   // a second request while waiting must not start another login
            } else if (test.phase === 2) {
                if (Backend.authWaiting) return
                test.check(banner.visible && text.text === "Sign-in was not completed.", "no failure feedback: " + text.text)
                Backend.startReauth()
            } else if (test.phase === 3) {
                if (Backend.authRequiredAccount !== "") return
                test.check(!banner.visible, "prompt stays after sign-in")
                authLog.reload()
                test.check(authLog.text() === "auth work\nauth work\n", "expected exactly two sign-ins, got: " + JSON.stringify(authLog.text()))
                test.check(Backend.loadingConvs && Backend.convs.count === 0, "inbox not requested again after sign-in")
                test.feed({type:"conversations",account:"work",folder:"INBOX",items:[test.row("w1"),test.row("w2")]})
                test.check(Backend.convs.count === 2 && !Backend.loadingConvs, "retried inbox did not render")
                test.feed({type:"authRequired",account:"work",operation:"conversations",id:""})
                test.check(banner.visible, "second expiry not shown")
                Backend.dismissReauth()
                test.check(!banner.visible && Backend.convs.count === 2, "dismiss did not clear the prompt or dropped rows")
                console.log("PASS: inbox auth prompt, waiting/failure feedback, retry after sign-in, dismiss")
                Qt.quit()
            }
            test.phase++
        }
    }
}
