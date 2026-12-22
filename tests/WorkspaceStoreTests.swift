// WorkspaceStoreTests.swift
// The issue data the store reads (WorkspaceStore.swift) and the nesting the list applies to it.

import Foundation

@MainActor func workspaceStoreTests() {
    test("WorkspaceStore: a bd list row decodes") {
        // Trimmed from a real `bd list --json` row.
        let json = #"""
        {"id": "bt-ah4.1", "title": "Freeform create", "status": "closed", "priority": 2,
         "issue_type": "feature", "assignee": "Charlie", "created_at": "2026-11-02T02:47:16Z",
         "updated_at": "2026-11-02T04:32:16Z", "dependency_count": 0, "parent": "bt-ah4"}
        """#
        let issue = try JSONDecoder().decode(StoredIssue.self, from: Data(json.utf8))
        check(issue.id, "bt-ah4.1")
        check(issue.issueType, "feature")
        check(issue.createdAt, "2026-11-02T02:47:16Z")
        check(issue.labels, nil)
    }

    test("WorkspaceStore: children nest under their parent, or move to the top level without it") {
        let tree = BeadsRunner.buildTree([
            sampleIssue("a"), sampleIssue("a.1", parent: "a"), sampleIssue("b.1", parent: "b"),
        ])
        check(tree.map(\.id), ["a", "b.1"])
        check(tree.first?.children?.map(\.id), ["a.1"])
    }
}

/// A list issue with only the fields a test cares about.
func sampleIssue(_ id: String, title: String = "Title", status: String = "open",
                 parent: String? = nil, updatedAt: String = "2026-11-02T00:00:00Z") -> BeadsIssue {
    BeadsIssue(id: id, title: title, status: status, priority: 2, issueType: "task", parentID: parent,
               dependencyCount: 0, dependentCount: 0, updatedAt: updatedAt, due: nil, deferUntil: nil,
               children: nil)
}
