import QtQuick
import QtTest
import Quickshell
import "."

// Search against the real daemon with delayed fake providers (search_test.go).
// Failures are collected so one run shows every broken scenario.
ShellRoot {
    id: test
    readonly property string scenario: Quickshell.env("MLQS_SCENARIO")
    property int step: -1
    property double started: 0
    property var failures: []
    property var toasts: []
    property bool sawB: false
    property bool sawQ: false
    MlqsWindow { id: mlqs; width: 700; Item { TestEvent { id: input } } }
    Connections { target: Backend; function onToast(text) { test.toasts = test.toasts.concat([text]) } }

    function check(ok, message) { if (!ok) failures = failures.concat([steps[step].name + ": " + message]) }
    function find(item, pred) {
        if (pred(item)) return item
        for (const c of item.children || []) { const f = find(c, pred); if (f) return f }
        return null
    }
    function root() { return mlqs.contentItem }
    function field() { return find(root(), it => it.placeholderText === "search…") }
    function emptyText() {
        const t = find(root(), it => it.objectName === "emptyState" || it.text === "empty")
        return t && t.visible ? t.text : ""
    }
    function notice() {
        const t = find(root(), it => it.objectName === "searchBoundNotice")
        return t && t.visible && !t.truncated ? t.text : ""
    }
    function count(prefix) { return rows().split(",").filter(r => r.indexOf(prefix) === 0).length }
    function banner() { return find(root(), it => it.objectName === "authBanner") }
    function rows() {
        const out = []
        for (let i = 0; i < Backend.convs.count; i++) out.push(Backend.convs.get(i).tid)
        return out.sort().join(",")
    }
    function has(id) { return rows().split(",").indexOf(id) >= 0 }
    function dupes() { return Backend.convs.count - new Set(rows().split(",")).size }
    function paging() { return Object.keys(Backend._pagingAccounts).length > 0 }
    function key(k, mods) { input.keyClick(k, mods || Qt.NoModifier, 0) }
    function search(q) { field().forceActiveFocus(); field().text = q; key(Qt.Key_Return) }
    function idle() { return !Backend.loadingConvs }
    function s(name, act, ready, verify, wait) { return { name: name, act: act, ready: ready, verify: verify, wait: wait || 0 } }

    readonly property var steps: scenario === "races" ? [
        s("boot", () => root().Window.window.requestActivate(),
          () => root().Window.window.active && idle() && rows() === "home-inbox,work-inbox", () => {}),
        s("B before A", () => { search("slowA"); search("fastB") },
          () => idle() && rows() !== "", () => check(rows() === "home-fastB,work-fastB" && notice() === "", "rows " + rows() + " notice '" + notice() + "'")),
        s("late A dropped", () => {}, () => true,
          () => check(rows() === "home-fastB,work-fastB" && idle(), "rows " + rows()), 1100),
        s("A-B-A", () => { test.sawB = false; search("slowA"); search("fastB"); search("slowA") },
          () => { if (rows().indexOf("fastB") >= 0) test.sawB = true; return idle() && rows() !== "" },
          () => check(!test.sawB && rows() === "home-slowA,work-slowA", "sawB=" + test.sawB + " rows " + rows()), 1100),
        s("partial failure", () => { test.toasts = []; search("partial") }, idle,
          () => check(rows() === "work-partial" && emptyText() === "" && test.toasts.some(t => t.indexOf("backend error") >= 0),
                      "rows " + rows() + " toasts " + test.toasts)),
        s("all failed", () => search("fail"), idle,
          () => check(rows() === "" && emptyText().indexOf("failed") >= 0, "empty text '" + emptyText() + "'")),
        s("flaky fails", () => search("flaky"), idle,
          () => check(rows() === "" && emptyText().indexOf("failed") >= 0, "empty text '" + emptyText() + "'")),
        s("retry same query", () => key(Qt.Key_R, Qt.ControlModifier), () => idle() && rows() !== "",
          () => check(rows() === "home-flaky,work-flaky" && emptyText() === "", "rows " + rows())),
        s("no matches", () => search("none"), idle,
          () => check(rows() === "" && emptyText() === "no matches", "empty text '" + emptyText() + "'")),
        s("expired", () => search("expired"), idle,
          () => { check(rows() === "work-expired" && banner().visible, "rows " + rows() + " banner " + banner().visible); Backend.dismissReauth() }),
        s("stale error", () => { test.toasts = []; search("slowfail"); search("fastB") }, () => idle() && rows() !== "",
          () => check(rows() === "home-fastB,work-fastB" && emptyText() === "" && test.toasts.length === 0,
                      "rows " + rows() + " toasts " + test.toasts), 1100),
        s("escape restores", () => { search("slowA"); field().forceActiveFocus(); key(Qt.Key_Escape) },
          () => idle() && Backend.unified,
          () => check(rows() === "home-inbox,work-inbox" && field().text === "", "rows " + rows()), 1100),
        s("account filter", () => { search("slowA"); Backend.selectAccount("work") }, () => idle() && rows() !== "",
          () => check(rows() === "work-inbox" && !Backend.searchView, "rows " + rows()), 1100),
        s("scoped failure", () => search("fail"), idle,
          () => check(rows() === "" && emptyText().indexOf("failed") >= 0, "empty text '" + emptyText() + "'")),
        s("scoped search", () => search("slowA"), () => idle() && rows() !== "",
          () => check(rows() === "work-slowA", "rows " + rows()), 1100),
    ] : scenario === "paging" ? [
        s("boot", () => root().Window.window.requestActivate(),
          () => root().Window.window.active && idle() && rows() === "imap-inbox,pagedA-inbox,pagedB-inbox", () => {}),
        s("first pages paint", () => search("q"), () => idle() && rows() !== "",
          () => check(has("pagedA-q-00") && has("pagedB-q-00") && has("imap-q") && notice().indexOf("up to 50") >= 0,
                      "rows " + rows() + " notice '" + notice() + "'")),
        s("fills the view unasked", () => {}, () => Backend.convs.count > 21 && !paging(),
          () => check(dupes() === 0, "dupes " + dupes()), 600),
        s("j pages to the end", () => {}, () => { key(Qt.Key_J); return Backend.convs.count === 51 && !paging() },
          () => check(dupes() === 0 && has("pagedA-q-24") && has("pagedB-q-24"), "rows " + rows())),
        s("stale pages dropped", () => { search("q"); test.sawQ = false },
          () => { if (Backend.convs.count > 0 && !test.sawQ) { search("r"); test.sawQ = true } return test.sawQ && idle() && rows() !== "" },
          () => check(Backend.convs.count >= 21 && rows().indexOf("-q") < 0, "rows " + rows()), 1500),
        s("page failure keeps rows", () => { test.toasts = []; search("fail") },
          () => idle() && Backend.convs.count === 20 && !paging(),
          () => check(emptyText() === "" && test.toasts.some(t => t.indexOf("backend error") >= 0), "toasts " + test.toasts), 1000),
        s("scoped page failure", () => { Backend.selectAccount("pagedA"); search("fail") },
          () => idle() && Backend.convs.count === 10 && !paging(), () => {}, 1000),
        s("scoped pages to the end", () => search("q"), () => { key(Qt.Key_J); return Backend.convs.count === 25 && !paging() },
          () => check(dupes() === 0 && rows().indexOf("pagedB") < 0 && notice() === "", "rows " + rows() + " notice '" + notice() + "'")),
        // IMAP has no cursor: 51 matches come back as 50, so the bound must stay on screen
        s("IMAP 51 matches", () => { Backend.selectUnified(); search("many51") },
          () => { key(Qt.Key_J); return idle() && Backend.convs.count === 100 && !paging() },
          () => check(count("imap-many51-") === 50 && count("pagedA-many51-") === 25 && count("pagedB-many51-") === 25
                      && notice().indexOf("Inbox only") >= 0, "imap " + count("imap-many51-") + " notice '" + notice() + "'"), 600),
        s("IMAP exactly 50", () => search("many50"), () => { key(Qt.Key_J); return idle() && Backend.convs.count === 100 && !paging() },
          () => check(count("imap-many50-") === 50 && notice() !== "", "notice '" + notice() + "'"), 600),
        s("IMAP scope failure", () => search("fail"), idle,
          () => check(Backend.convs.count === 20 && emptyText() === "" && notice() !== "", "rows " + Backend.convs.count), 1000),
        s("IMAP-only scope", () => { Backend.selectAccount("imap"); search("many51") }, () => idle() && rows() !== "",
          () => check(Backend.convs.count === 50 && notice() !== "", "rows " + Backend.convs.count + " notice '" + notice() + "'")),
        s("IMAP-only no matches", () => search("none"), idle,
          () => check(emptyText() === "no matches" && notice() !== "", "empty '" + emptyText() + "' notice '" + notice() + "'")),
        s("IMAP-only failure", () => search("fail"), idle,
          () => check(rows() === "" && emptyText().indexOf("failed") >= 0 && notice() !== "", "empty '" + emptyText() + "'")),
        s("notice leaves with search", () => { field().forceActiveFocus(); key(Qt.Key_Escape) }, () => !Backend.searchView && idle(),
          () => check(notice() === "", "notice '" + notice() + "'")),
    ] : scenario === "ghost" ? [
        s("boot with unauthorized account", () => {}, () => idle() && rows() === "work-inbox", () => {}),
        s("search all", () => search("slowA"), () => idle() && rows() !== "",
          () => check(rows() === "work-slowA" && test.toasts.some(t => t.indexOf("not authorized") >= 0), "rows " + rows() + " toasts " + test.toasts)),
        s("pick unauthorized", () => Backend.selectAccount("ghost"), idle, () => {}),
        s("search unauthorized", () => search("x"), idle,
          () => check(emptyText().indexOf("failed") >= 0, "empty text '" + emptyText() + "'")),
    ] : [
        s("no accounts", () => search("x"), idle,
          () => check(rows() === "" && emptyText() === "no matches", "empty text '" + emptyText() + "'"), 300),
    ]

    Timer {
        interval: 50; running: true; repeat: true
        onTriggered: {
            const now = Date.now()
            if (test.step >= 0) {
                const st = test.steps[test.step]
                const elapsed = now - test.started
                if (!st.ready() && elapsed < 5000) return
                if (elapsed < st.wait) return
                if (elapsed >= 5000) test.failures = test.failures.concat([st.name + ": timed out, loading=" + Backend.loadingConvs + " rows " + test.rows()])
                else st.verify()
            }
            if (++test.step >= test.steps.length) {
                for (const f of test.failures) console.log("FAIL: " + f)
                if (test.failures.length === 0) console.log("PASS: search " + test.scenario)
                Qt.quit()
                return
            }
            test.started = now
            test.steps[test.step].act()
        }
    }
}
