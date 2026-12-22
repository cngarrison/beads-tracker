// FreeformCreateTests.swift
// The local search for issues that a described issue may refer to, and what is made of Claude's
// answer (FreeformCreate.swift). The answers are canned: no request is sent.

import Foundation

@MainActor func freeformCreateTests() async {
    test("FreeformCreate: search puts issues named by id first, then open, then closed matches") {
        // Enough newer closed issues that an old one is found only through its title.
        let recent = (1...15).map {
            sampleIssue("r-\($0)", title: "Other", status: "closed", updatedAt: "2026-11-03T00:00:00Z")
        }
        let old = "2026-01-01T00:00:00Z"
        let found = FreeformCreate.candidates(from: recent + [
            sampleIssue("open-1"),
            sampleIssue("old-match", title: "Watcher hangs", status: "closed", updatedAt: old),
            sampleIssue("old-other", title: "Icon colours", status: "closed", updatedAt: old),
            sampleIssue("old-named", title: "Icon size", status: "closed", updatedAt: old),
        ], text: "The watcher stops at quit, see old-named")
        check(Array(found.map(\.id).prefix(3)), ["old-named", "open-1", "old-match"])
        check(found.contains { $0.id == "old-other" }, false)
    }

    await asyncTest("FreeformCreate: suggestions are trimmed, without blanks or repeats, and stay out of the form") {
        let proposal = try await propose(answer: [
            "title": "Count child issues", "description": "CNG wants suggestions.", "design": "Use the status bar.",
            "suggestions": ["  281 issues \n", "", "   ", "234 top-level", "281 issues"],
        ]).proposal
        check(proposal.suggestions, ["281 issues", "234 top-level"])
        check(proposal.fields.title, "Count child issues")
        check(proposal.fields.description, "CNG wants suggestions.")
        check(proposal.fields.designNotes, "Use the status bar.")
    }

    await asyncTest("FreeformCreate: an answer without suggestions gives none") {
        let proposal = try await propose(answer: ["title": "Count child issues"]).proposal
        check(proposal.suggestions, [])
        check(proposal.fields.title, "Count child issues")
        check(proposal.fields.designNotes, "")
    }

    await asyncTest("FreeformCreate: the request's schema lists every property as required") {
        let request = try await propose(answer: [:]).request
        let format = (request["output_config"] as? [String: Any])?["format"] as? [String: Any]
        guard let schema = format?["schema"] as? [String: Any] else { throw TestError("no schema in the request") }
        // The answer itself, then each link and each duplicate.
        let objects = objectSchemas(in: schema)
        check(objects.count, 3)
        for object in objects {
            let properties = object["properties"] as? [String: Any] ?? [:]
            check((object["required"] as? [String] ?? []).sorted(), properties.keys.sorted())
        }
        check((schema["properties"] as? [String: Any])?["suggestions"] != nil, true)
    }
}

/// Runs `FreeformCreate.propose` with `answer` as Claude's answer. Also returns the request made.
@MainActor private func propose(answer: [String: Any]) async throws -> (proposal: IssueProposal, request: [String: Any]) {
    let text = String(decoding: try JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
    let message = try JSONSerialization.data(withJSONObject: [
        "stop_reason": "end_turn", "content": [["type": "text", "text": text]],
    ] as [String: Any])
    var sent = Data()
    NetworkStub.respond = { sent = $0; return message }
    defer { NetworkStub.respond = nil }
    let proposal = try await FreeformCreate.propose(
        text: "Any ideas?", current: IssueFormFields(), candidates: [], initials: "CNG",
        model: "test-model", effort: "low", maxTokens: 8_000, apiKey: "not-a-key")
    return (proposal, try JSONSerialization.jsonObject(with: sent) as? [String: Any] ?? [:])
}

/// Every schema with properties in `schema`, itself included.
private func objectSchemas(in schema: [String: Any]) -> [[String: Any]] {
    let nested = schema.values.compactMap { $0 as? [String: Any] }.flatMap(objectSchemas)
    return (schema["properties"] is [String: Any] ? [schema] : []) + nested
}
