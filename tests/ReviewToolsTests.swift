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
        check(findMatchCount("filter", in: detail), 3)   // the title is not a searched section
        check(findMatchCount("missing", in: detail), 0)
        check(findMatchCount("", in: detail), 0)
    }
}
