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
                ["reference": "docs/made-up.md", "reason": "not in the issue"],
            ],
        ])
        check(answer.text, "The design note is docs/design/sync.md.")
        check(answer.documents, [.init(reference: "docs/design/sync.md", reason: "design note"),
                                 .init(reference: "docs/study.md", reason: "in the title")])
        // The question, the item and the linked issues are all sent.
        check(request.contains("Which note?"), true)
        check(request.contains("Question 2 in the design note"), true)
        check(request.contains("x-0 | parent-child | Sync epic"), true)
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

/// Runs `QuickChat.ask` with `answer` as Claude's answer. Also returns the text of the request made.
@MainActor private func ask(answer: [String: Any]) async throws -> (QuickChatAnswer, String) {
    let text = String(decoding: try JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
    let message = try JSONSerialization.data(withJSONObject: [
        "stop_reason": "end_turn", "content": [["type": "text", "text": text]],
    ] as [String: Any])
    let json = #"""
    {"id": "x-1", "title": "Study docs/study.md", "description": "See docs/design/sync.md, the design note.",
     "notes": "Question 2 in the design note is still yours to answer.", "status": "open", "priority": 2,
     "updated_at": "2026-11-02T00:00:00Z", "dependencies": [
       {"id": "x-0", "title": "Sync epic", "status": "open", "priority": 2, "dependency_type": "parent-child"}]}
    """#
    let detail = try JSONDecoder().decode(BeadsIssueDetail.self, from: Data(json.utf8))
    let item = ReviewItem(section: "Notes", kind: .question, quote: "Question 2 in the design note is still yours to answer.")
    var sent = Data()
    NetworkStub.respond = { sent = $0; return message }
    defer { NetworkStub.respond = nil }
    let result = try await QuickChat.ask("Which note?", about: item, detail: detail, initials: "CNG",
                                         model: "test-model", effort: "low", maxTokens: 8_000, apiKey: "not-a-key")
    let request = try JSONSerialization.jsonObject(with: sent) as? [String: Any]
    let user = (request?["messages"] as? [[String: Any]])?.first?["content"] as? String
    return (result, user ?? "")
}
