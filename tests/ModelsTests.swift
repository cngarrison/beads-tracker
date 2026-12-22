// ModelsTests.swift
// Decoding `bd show --json` into the detail and form models (Models.swift).

import Foundation

/// Made-up values in the shape of real `bd show --json --include-comments` output.
private let showJSON = #"""
[
  {
    "id": "bt-ah4.2",
    "title": "Freeform update",
    "description": "A box next to 'Add note'.",
    "acceptance_criteria": "Only ticked actions run.",
    "status": "closed",
    "priority": 1,
    "issue_type": "feature",
    "owner": "someone@example.com",
    "created_at": "2026-11-02T02:47:17Z",
    "updated_at": "2026-11-02T07:01:59Z",
    "labels": ["claude", "ui"],
    "dependencies": [
      {
        "id": "bt-ah4",
        "title": "Claude helpers",
        "status": "open",
        "priority": 2,
        "dependency_type": "parent-child"
      }
    ]
  }
]
"""#

@MainActor func modelsTests() {
    test("Models: bd show JSON decodes") {
        let details = try JSONDecoder().decode([BeadsIssueDetail].self, from: Data(showJSON.utf8))
        check(details.count, 1)
        guard let d = details.first else { return }
        check(d.id, "bt-ah4.2")
        check(d.acceptanceCriteria, "Only ticked actions run.")
        check(d.issueType, "feature")
        check(d.updatedAt, "2026-11-02T07:01:59Z")
        check(d.dependencies?.first?.dependencyType, "parent-child")
        check(d.notes, nil)
    }

    test("Models: the edit form is filled from an issue") {
        let details = try JSONDecoder().decode([BeadsIssueDetail].self, from: Data(showJSON.utf8))
        guard let d = details.first else { return check(details.count, 1) }
        let fields = IssueFormFields.from(d)
        check(fields.issueType, .feature)
        check(fields.priority, .p1)
        check(fields.labels, "claude, ui")
        check(fields.notes, "")
        check(fields.assignee, "")   // unassigned, though it has an owner
    }
}
