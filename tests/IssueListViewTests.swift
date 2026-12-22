// IssueListViewTests.swift
// The issue count above the list (IssueListView.swift), for trees nested by BeadsRunner.buildTree.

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
}

/// The count shown for these issues once nested. The view gets its total from `allIssueIDs`,
/// which is private, so the tree is counted here instead.
private func countText(_ flat: [BeadsIssue]) -> String {
    func total(_ issues: [BeadsIssue]) -> Int { issues.reduce(0) { $0 + 1 + total($1.children ?? []) } }
    let tree = BeadsRunner.buildTree(flat)
    return issueCountText(total: total(tree), topLevel: tree.count)
}
