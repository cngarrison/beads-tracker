// WorkspaceStoreTests.swift
// The issue data the store reads (WorkspaceStore.swift) and the nesting the list applies to it.

import Foundation

@MainActor func workspaceStoreTests() async {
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

    await asyncTest("WorkspaceStore: comments are read only once a window searches them, and then follow events") {
        let bd = try fakeBD(comments: #"echo '[{"id": "x-1", "comments": [{"id": "c1", "text": "Looks good"}]}, {"id": "x-2"}]'"#)
        defer { try? FileManager.default.removeItem(at: bd) }
        let store = WorkspaceStore(path: "")
        store.rebaseline()
        await waitUntil("the list") { store.hasLoaded }
        check(store.comments, nil)
        store.useComments(true)
        await waitUntil("the comments") { store.comments != nil }
        check(store.comments, ["x-1": ["c1": "Looks good"]])

        // Trimmed from a real `bd events tail` record.
        let json = #"""
        {"seq": 1, "ts": "2999-01-01T00:00:00Z", "op": "comment", "issue_id": "x-2", "actor": "Tester",
         "comment": {"id": "c2", "author": "Tester", "text": "hello there"}}
        """#
        store.apply(try JSONDecoder().decode(JournalEvent.self, from: Data(json.utf8)))
        check(store.comments, ["x-1": ["c1": "Looks good"], "x-2": ["c2": "hello there"]])
    }

    await asyncTest("WorkspaceStore: a bd that can't list comments still gives the list") {
        let bd = try fakeBD(comments: "echo 'unknown flag: --include-comments' >&2; exit 1")
        defer { try? FileManager.default.removeItem(at: bd) }
        let store = WorkspaceStore(path: "")
        store.useComments(true)
        store.rebaseline()
        await waitUntil("the comments to fail") { store.commentsError != nil }
        check(store.commentsError?.contains("unknown flag"), true)
        check(store.issues.map(\.id), ["x-1"])
        check(store.errorMessage, nil)
    }
}

/// A `bd` that lists one issue, or runs the shell command `comments` when asked for comments.
private func fakeBD(comments: String) throws -> URL {
    let bd = TestIsolation.bin.appendingPathComponent("bd")
    try """
    #!/bin/sh
    case "$*" in
    *--include-comments*) \(comments) ;;
    *) echo '[{"id": "x-1", "title": "T", "status": "open", "priority": 2, "updated_at": "2026-11-02T00:00:00Z"}]' ;;
    esac
    """.write(to: bd, atomically: false, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bd.path)
    return bd
}

/// A list issue with only the fields a test cares about.
func sampleIssue(_ id: String, title: String = "Title", status: String = "open",
                 parent: String? = nil, updatedAt: String = "2026-11-02T00:00:00Z") -> BeadsIssue {
    BeadsIssue(id: id, title: title, status: status, priority: 2, issueType: "task", parentID: parent,
               dependencyCount: 0, dependentCount: 0, updatedAt: updatedAt, due: nil, deferUntil: nil,
               children: nil)
}
