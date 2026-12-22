// IssueListViewTests.swift
// The issue count above the list, for trees nested by BeadsRunner.buildTree, and the estimated
// height of a Markdown section before its page is measured (IssueListView.swift).

import Foundation

@MainActor func issueListViewTests() {
    test("IssueListView: the count of a flat list has no top-level part") {
        check(countText([sampleIssue("a"), sampleIssue("b")]), "2 issues")
    }

    test("IssueListView: one issue is singular") {
        check(countText([sampleIssue("a")]), "1 issue")
    }

    test("IssueListView: children and grandchildren are counted, with the top level beside them") {
        check(countText([
            sampleIssue("a"), sampleIssue("a.1", parent: "a"), sampleIssue("a.1.1", parent: "a.1"), sampleIssue("b"),
        ]), "4 issues \u{00B7} 2 top-level")
    }

    test("IssueListView: a child whose parent is filtered out counts as top-level") {
        check(countText([sampleIssue("a"), sampleIssue("b.1", parent: "b")]), "2 issues")
        check(countText([sampleIssue("a"), sampleIssue("a.1", parent: "a"), sampleIssue("b.1", parent: "b")]),
              "3 issues \u{00B7} 2 top-level")
    }

    test("IssueListView: an empty list counts none") {
        check(countText([]), "0 issues")
    }

    test("IssueListView: a section's estimated height follows its text") {
        let line = estimatedMarkdownHeight("One line", width: 400)
        check(estimatedMarkdownHeight("One line\n\n\nAnother", width: 400), line * 2)   // blank lines add nothing
        check(estimatedMarkdownHeight("", width: 400) > 0, true)

        let long = String(repeating: "words that wrap ", count: 40)
        check(estimatedMarkdownHeight(long, width: 400) > line * 5, true)
        check(estimatedMarkdownHeight(long, width: 280) > estimatedMarkdownHeight(long, width: 800), true)
    }

    test("IssueListView: links count only their text, and numbered lines count as list items") {
        let link = "[Guide](https://example.com/a/long/address/that/is/not/shown/in/the/panel/at/all.html)"
        check(estimatedMarkdownHeight("- \(link)", width: 280), estimatedMarkdownHeight("- Guide", width: 280))
        check(estimatedMarkdownHeight("1. Step", width: 400), estimatedMarkdownHeight("- Step", width: 400))
    }

    test("IssueListView: code blocks count every line, and one left open still counts") {
        let two = estimatedMarkdownHeight("```\na\nb\n```", width: 400)
        let three = estimatedMarkdownHeight("```\na\n\nb\n```", width: 400)
        check(three > two, true)   // unlike in text, a blank line shows
        check(estimatedMarkdownHeight("```\na\nb", width: 400), two)
    }
}

/// The count shown for these issues once nested. The view gets its total from `allIssueIDs`,
/// which is private, so the tree is counted here instead.
private func countText(_ flat: [BeadsIssue]) -> String {
    func total(_ issues: [BeadsIssue]) -> Int { issues.reduce(0) { $0 + 1 + total($1.children ?? []) } }
    let tree = BeadsRunner.buildTree(flat)
    return issueCountText(total: total(tree), topLevel: tree.count)
}
