// FreeformUpdateTests.swift
// Answers to the brief's open questions in a Describe changes request (FreeformUpdate.swift).
// Claude's answers are canned: no request is sent.

import Foundation

@MainActor func freeformUpdateTests() async {
    test("FreeformUpdate: a request is kept per issue until it is blank") {
        DescribeDrafts.save("bump to P1", workspace: "/w", issueID: "x-1")
        check(DescribeDrafts.text(workspace: "/w", issueID: "x-1"), "bump to P1")
        check(DescribeDrafts.text(workspace: "/w", issueID: "x-2"), "")
        check(DescribeDrafts.text(workspace: "/other", issueID: "x-1"), "")
        DescribeDrafts.save(" \n", workspace: "/w", issueID: "x-1")
        check(DescribeDrafts.text(workspace: "/w", issueID: "x-1"), "")
    }

    let questions = [
        ReviewItem(section: "Notes", kind: .question, quote: "(1) Keep the default?", label: "(1)"),
        ReviewItem(section: "Notes", kind: .decision, quote: "(2) Which option should we take?",
                   options: [ReviewOption(label: "Option A", detail: ""), ReviewOption(label: "Option B", detail: "")],
                   label: "(2)"),
    ]

    await asyncTest("FreeformUpdate: an answer becomes the reply the brief would record, before the request") {
        let (proposal, request) = try await propose(answer: [
            "actions": [["kind": "priority", "value": "1", "link_type": "", "reason": ""],
                        ["kind": "answer", "value": "made up", "link_type": "", "reason": ""]],
            "answers": [["question": "q2", "answer": " Option B, it's simpler "]], "unclear": [],
        ], questions: questions)
        check(proposal.actions.map(\.kind), [.priority, .answer, .note])
        let reply = proposal.actions[1].value
        check(reply, formatReply("Option B, it's simpler", ref: questions[1].replyRef, label: "(2)", initials: "CNG"))
        check(isAnswered(questions[1], notes: reply), true)
        check(isAnswered(questions[0], notes: reply), false)
        check(request.contains("q2: (2) Which option should we take? [options: Option A / Option B]"), true)
    }

    await asyncTest("FreeformUpdate: answers that match no question, repeat one or are blank are not recorded") {
        let (proposal, _) = try await propose(answer: [
            "actions": [], "unclear": [],
            "answers": [["question": "q3", "answer": "Yes"], ["question": "q1", "answer": " "],
                        ["question": "q1", "answer": "Yes"], ["question": "q1", "answer": "No"]],
        ], questions: questions)
        check(proposal.actions.map(\.kind), [.answer, .note])
        check(proposal.skipped.count, 2)
    }

    await asyncTest("FreeformUpdate: without open questions, none are asked about") {
        let (proposal, request) = try await propose(answer: ["actions": [], "unclear": []], questions: [])
        check(proposal.actions.map(\.kind), [.note])
        check(request.contains("questions"), false)
        check(request.contains("answers"), false)
    }
}

/// Runs `FreeformUpdate.propose` with `answer` as Claude's answer. Also returns the request's
/// text: its prompt, message and schema.
@MainActor private func propose(answer: [String: Any], questions: [ReviewItem]) async throws -> (UpdateProposal, String) {
    let text = String(decoding: try JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
    let message = try JSONSerialization.data(withJSONObject: [
        "stop_reason": "end_turn", "content": [["type": "text", "text": text]],
    ] as [String: Any])
    let json = #"{"id": "x-1", "title": "T", "status": "open", "priority": 2, "updated_at": "2026-11-02T00:00:00Z"}"#
    let detail = try JSONDecoder().decode(BeadsIssueDetail.self, from: Data(json.utf8))
    var sent = Data()
    NetworkStub.respond = { sent = $0; return message }
    defer { NetworkStub.respond = nil }
    let proposal = try await FreeformUpdate.propose(
        text: "Bump to P1 and take B", detail: detail, candidates: [], questions: questions, initials: "CNG",
        model: "test-model", effort: "low", maxTokens: 8_000, apiKey: "not-a-key")
    return (proposal, String(decoding: sent, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/"))   // JSON escapes slashes
}
