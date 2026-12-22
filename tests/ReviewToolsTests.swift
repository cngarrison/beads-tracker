// ReviewToolsTests.swift
// Question labels, matching replies to questions, and the find bar's count (ReviewTools.swift).

import Foundation

@MainActor func reviewToolsTests() {
    test("ReviewTools: question labels are recognised") {
        check(itemLabel("(3) Which option?"), "(3)")
        check(itemLabel("- Q4. Keep the default?"), "Q4.")
        check(itemLabel("b) Leave it as it is"), "b)")
        check(itemLabel("Which option?"), nil)
    }

    test("ReviewTools: a recorded reply answers its own question only") {
        let first = ReviewItem(section: "Notes", kind: .question, quote: "Q1. Keep the default?", label: "Q1.")
        let second = ReviewItem(section: "Notes", kind: .question, quote: "Q2. Keep the default?", label: "Q2.")
        let notes = formatReply("Yes", ref: first.replyRef, label: first.label, initials: "CNG")
        check(isAnswered(first, notes: notes), true)
        check(isAnswered(second, notes: notes), false)
        check(isAnswered(first, notes: nil), false)
    }

    test("ReviewTools: a reply to a long question still matches") {
        let long = "Should the list keep its scroll position when the filters change, or go back to the top?"
        let item = ReviewItem(section: "Design", kind: .question, quote: long)
        let notes = formatReply("Keep it", ref: item.replyRef, initials: "CNG")
        check(notes.contains("\u{2026}"), true)   // the reply quotes a shortened question
        check(isAnswered(item, notes: notes), true)
    }

    test("ReviewTools: find counts matches in any case, across sections") {
        let json = #"""
        {"id": "x-1", "title": "Filter", "description": "Filter the list. The filter is saved.",
         "notes": "FILTER", "status": "open", "priority": 2, "updated_at": "2026-11-02T00:00:00Z"}
        """#
        let detail = try JSONDecoder().decode(BeadsIssueDetail.self, from: Data(json.utf8))
        func matches(_ term: String) -> Int { findUnits(term, in: [detail]).reduce(0) { $0 + $1.sourceCount } }
        check(matches("filter"), 3)   // the title is not a searched section
        check(matches("missing"), 0)
        check(matches(""), 0)
    }

    test("ReviewTools: find steps through every match and wraps round") {
        let json = #"""
        {"id": "x-1", "title": "T", "description": "filter, filter", "status": "open", "priority": 2,
         "updated_at": "2026-11-02T00:00:00Z", "comments": [
           {"id": "c1", "author": "a", "text": "nothing", "created_at": "2026-11-02T00:00:00Z"},
           {"id": "c2", "author": "a", "text": "filter", "created_at": "2026-11-02T00:00:00Z"}]}
        """#
        let detail = try JSONDecoder().decode(BeadsIssueDetail.self, from: Data(json.utf8))
        let units = findUnits("filter", in: [detail])
        let navigator = FindNavigator()
        navigator.reset(term: "filter")
        @MainActor func places(forward: Bool) -> [Int?] {
            (0..<4).map { _ in navigator.move(forward: forward, units: units); return navigator.ordinal(units) }
        }
        check(places(forward: true), [1, 2, 3, 1])
        check(places(forward: false), [3, 2, 1, 3])
        navigator.reset(term: "other")
        check(navigator.ordinal(units), nil)
    }

    test("ReviewTools: an unsent reply is saved as it is typed, until it is removed") {
        let store = ReplyDraftStore()
        let reply = store.open(workspace: "/w", issueID: "x-1", item: "q", ref: "Keep it?", label: "Q1.")
        check(ReplyDraftStore().drafts(workspace: "/w", issueID: "x-1").count, 0)   // nothing typed yet
        reply.text = "Yes, because"

        let relaunched = ReplyDraftStore()   // reads what was saved, as after a quit
        let restored = relaunched.drafts(workspace: "/w", issueID: "x-1")
        check(restored.map(\.text), ["Yes, because"])
        check(restored.first?.ref, "Keep it?")
        check(restored.first?.label, "Q1.")
        check(relaunched.drafts(workspace: "/other", issueID: "x-1").count, 0)
        check(relaunched.drafts(workspace: "/w", issueID: "x-2").count, 0)

        restored.forEach(relaunched.remove)
        check(ReplyDraftStore().drafts(workspace: "/w", issueID: "x-1").count, 0)
    }

    test("ReviewTools: opening another reply keeps typed drafts and closes blank ones") {
        let store = ReplyDraftStore()
        let note = store.open(workspace: "/w", issueID: "x-1")
        note.text = "A note"
        store.open(workspace: "/w", issueID: "x-1", item: "a", ref: "A?")
        store.open(workspace: "/w", issueID: "x-1", item: "b", ref: "B?")
        check(store.drafts(workspace: "/w", issueID: "x-1").map(\.item), [nil, "b"])
        check(store.open(workspace: "/w", issueID: "x-1") === note, true)
        store.remove(note)
    }
}
