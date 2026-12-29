// QuickChatTests.swift
// What is made of Claude's answer about a Needs-you item, and where its documents lead
// (QuickChat.swift). The answers are canned: no request is sent.

import Foundation

@MainActor func quickChatTests() async {
    await asyncTest("QuickChat: only documents written in the issue are kept, once each") {
        let (answer, request) = try await ask(answer: [
            "answer": " The design note is docs/design/sync.md. ",
            "documents": [
                ["reference": "`docs/design/sync.md`", "reason": "design note"],
                ["reference": "docs/design/sync.md", "reason": "again"],
                ["reference": "docs/study.md", "reason": "in the title"],
                ["reference": "docs/epic.md", "reason": "in a linked issue's title"],
                ["reference": "docs/made-up.md", "reason": "not in the issue"],
            ],
        ])
        check(answer.text, "The design note is docs/design/sync.md.")
        check(answer.documents, [.init(reference: "docs/design/sync.md", reason: "design note"),
                                 .init(reference: "docs/study.md", reason: "in the title"),
                                 .init(reference: "docs/epic.md", reason: "in a linked issue's title")])
        // The question, the item and the linked issues are all sent.
        check(request.contains("Which note?"), true)
        check(request.contains("Question 2 in the design note"), true)
        check(request.contains("x-0 | parent-child | Sync epic"), true)
    }

    await asyncTest("QuickChat: Claude looks in other issues, and a document it finds there is kept") {
        let (answer, requests) = try await ask(answers: [
            toolUse(("read_issue", ["id": "X-0"]), ("search_issues", ["query": "docs/made-up.md"])),
            toolUse(("search_issues", ["query": "SYNC plan"])),
            message(["answer": "It is in x-0.", "documents": [
                ["reference": "docs/plan.md", "reason": "read"], ["reference": "docs/found.md", "reason": "searched"],
                ["reference": "docs/made-up.md", "reason": "only in Claude's own search"],
            ]]),
        ], others: [
            try detail(id: "x-0", title: "Sync epic", description: "The plan is docs/plan.md."),
            try detail(id: "x-2", title: "Old", description: "Sync plan: see docs/found.md for it."),
        ])
        check(answer.documents.map(\.reference), ["docs/plan.md", "docs/found.md"])
        check(requests.count, 3)
        // Claude's turn goes back as it came, followed by one message with every result.
        let messages = requests[1]["messages"] as? [[String: Any]] ?? []
        check(messages.map { $0["role"] as? String }, ["user", "assistant", "user"])
        check((messages[1]["content"] as? [[String: Any]])?.first?["signature"] as? String, "signed")
        let results = messages[2]["content"] as? [[String: Any]] ?? []
        check(results.map { $0["tool_use_id"] as? String }, ["call-0", "call-1"])
        check((results[0]["content"] as? String)?.contains("docs/plan.md"), true)
        check(results[1]["content"] as? String, "No other issue has all of those words.")
    }

    await asyncTest("QuickChat: after the last round of lookups, Claude has to answer") {
        let look = toolUse(("read_issue", ["id": "x-9"]))
        let (_, requests) = try await ask(
            answers: Array(repeating: look, count: 4) + [message(["answer": "Not found.", "documents": [Any]()])],
            others: [try detail(id: "x-0", title: "Sync epic", description: "")])
        check(requests.map { ($0["tool_choice"] as? [String: String])?["type"] }, [nil, nil, nil, nil, "none"])
    }

    test("QuickChat: a long issue is cut between words, and a search excerpt keeps whole paths") {
        let path = "docs/" + String(repeating: "long-", count: 60) + "name.md"
        let lookup = IssueLookup(issues: [
            "x-3": try detail(id: "x-3", title: "Long", description: String(repeating: "word ", count: 10_000)),
            "x-4": try detail(id: "x-4", title: "Path", description: "before \(path) after"),
        ])
        let long = lookup.run("read_issue", ["id": "x-3"]).text
        check(long.count < IssueLookup.maxLength + 100, true)
        check(long.contains("word\n\n(The rest"), true)
        check(lookup.run("search_issues", ["query": "BEFORE"]).text, "x-4 | open | Path\n  Description: before \(path)")
        check(lookup.run("read_issue", ["id": "x-5"]).isError, true)
    }

    test("QuickChat: a document is found by its path in the repository, without its line or heading") {
        let repo = TestIsolation.directory.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("docs"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        let note = repo.appendingPathComponent("docs/note.md")
        let script = repo.appendingPathComponent("run.command")
        let link = repo.appendingPathComponent("link.md")
        for file in [note, script] { try Data().write(to: file) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: script)

        let alias = repo.appendingPathComponent("alias.md")
        try URL.writeBookmarkData(try script.bookmarkData(options: .suitableForBookmarkFile), to: alias)

        func target(_ reference: String) -> DocumentTarget { QuickChat.target(of: reference, workingDirectory: repo.path) }
        for reference in ["docs/note.md", "./docs/note.md", "docs/note.md:12", "docs/note.md:12-20", "docs/note.md#question-2", note.path] {
            check(target(reference), .file(note, opens: true))
        }
        check(target("docs/other.md"), .missing)
        // Never opened, only shown in the Finder: opening these could run something.
        check(target("run.command"), .file(script, opens: false))
        check(target("link.md"), .file(link, opens: false))
        check(try alias.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile, true)
        check(target("alias.md"), .file(alias, opens: false))
        if case .file(_, let opens) = target("docs") { check(opens, false) } else { check("missing", "a folder") }
    }

    test("QuickChat: only web addresses open as links") {
        check(QuickChat.target(of: "https://example.com/note#q2", workingDirectory: "/"),
              .web(URL(string: "https://example.com/note#q2")!))
        check(QuickChat.target(of: "ssh://example.com/note", workingDirectory: "/"), .missing)
    }
}

/// Runs `QuickChat.ask` with `answer` as Claude's answer and no other issues to look in. Also
/// returns the text of the request made.
@MainActor private func ask(answer: [String: Any]) async throws -> (QuickChatAnswer, String) {
    let (result, requests) = try await ask(answers: [message(answer)], others: [])
    check(requests.first?["tools"] == nil, true)
    return (result, (requests.first?["messages"] as? [[String: Any]])?.first?["content"] as? String ?? "")
}

/// Runs `QuickChat.ask` with `answers` as the API's responses, in order. Also returns the requests.
@MainActor private func ask(answers: [[String: Any]], others: [BeadsIssueDetail]) async throws -> (QuickChatAnswer, [[String: Any]]) {
    let responses = try answers.map { try JSONSerialization.data(withJSONObject: $0) }
    let json = #"""
    {"id": "x-1", "title": "Study docs/study.md", "description": "See docs/design/sync.md, the design note.",
     "notes": "Question 2 in the design note is still yours to answer.", "status": "open", "priority": 2,
     "updated_at": "2026-11-02T00:00:00Z", "dependencies": [
       {"id": "x-0", "title": "Sync epic (docs/epic.md)", "status": "open", "priority": 2, "dependency_type": "parent-child"}]}
    """#
    let issue = try JSONDecoder().decode(BeadsIssueDetail.self, from: Data(json.utf8))
    let item = ReviewItem(section: "Notes", kind: .question, quote: "Question 2 in the design note is still yours to answer.")
    var sent: [Data] = []
    NetworkStub.respond = { sent.append($0); return sent.count <= responses.count ? responses[sent.count - 1] : Data() }
    defer { NetworkStub.respond = nil }
    let result = try await QuickChat.ask("Which note?", about: item, detail: issue,
                                         others: Dictionary(uniqueKeysWithValues: others.map { ($0.id, $0) }), initials: "CNG",
                                         model: "test-model", effort: "low", maxTokens: 8_000, apiKey: "not-a-key")
    return (result, try sent.map { try JSONSerialization.jsonObject(with: $0) as? [String: Any] ?? [:] })
}

/// An API response with `answer` as its final answer.
private func message(_ answer: [String: Any]) -> [String: Any] {
    let text = (try? JSONSerialization.data(withJSONObject: answer)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    return ["stop_reason": "end_turn", "content": [["type": "text", "text": text]]]
}

/// An API response that asks for these tools to be run.
private func toolUse(_ calls: (String, [String: String])...) -> [String: Any] {
    let thinking: [String: Any] = ["type": "thinking", "thinking": "", "signature": "signed"]
    return ["stop_reason": "tool_use", "content": [thinking] + calls.enumerated().map { index, call -> [String: Any] in
        ["type": "tool_use", "id": "call-\(index)", "name": call.0, "input": call.1]
    }]
}

private func detail(id: String, title: String, description: String) throws -> BeadsIssueDetail {
    let json: [String: Any] = ["id": id, "title": title, "description": description, "status": "open", "priority": 2,
                               "updated_at": "2026-11-02T00:00:00Z"]
    return try JSONDecoder().decode(BeadsIssueDetail.self, from: JSONSerialization.data(withJSONObject: json))
}
