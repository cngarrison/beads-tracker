// QuickChat.swift
// Ask Claude about a Needs-you item: one question and one answer about the issue, with the
// documents it refers to picked out so they can be opened. Nothing in the issue changes.

import SwiftUI
import AppKit

/// Claude's answer, already checked: every document in it is written in the text that was sent.
struct QuickChatAnswer {
    struct Document: Hashable {
        /// The path or web address, as the issue writes it.
        let reference: String
        let reason: String
    }
    let text: String
    let documents: [Document]
}

/// Where a document reference leads on this Mac.
enum DocumentTarget: Equatable {
    case web(URL)
    /// `opens` is false for a file that is only shown in the Finder: opening one can run it
    /// (scripts, apps), and the path comes from issue text anyone may have written.
    case file(URL, opens: Bool)
    case missing
}

enum QuickChat {
    static let defaultQuestion = "Which document or file does this refer to?"

    private static let openableExtensions: Set<String> = [
        "md", "markdown", "txt", "text", "rst", "adoc", "log", "csv", "json", "yaml", "yml", "toml",
        "pdf", "html", "htm", "png", "jpg", "jpeg", "gif", "webp",
    ]

    /// Finds a reference from the issue text: a web address, or a file by its path from the
    /// repository (or an absolute or `~` path), without any `:line` or `#heading` after it.
    static func target(of reference: String, workingDirectory: String) -> DocumentTarget {
        if reference.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil {
            return URL(string: reference).map { .web($0) } ?? .missing
        }
        let withoutPlace = reference.replacingOccurrences(of: #"(#.*|(:\d+)+(-\d+)?)$"#, with: "", options: .regularExpression)
        for path in [reference, withoutPlace] where !path.isEmpty {
            let full = (path as NSString).expandingTildeInPath
            let url = full.hasPrefix("/") ? URL(fileURLWithPath: full)
                : URL(fileURLWithPath: workingDirectory, isDirectory: true).appendingPathComponent(full)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            // By the real file, so a link can't pass for a document. A Finder alias is a file of
            // its own that opens what it points to; one that can't be checked isn't opened.
            let real = url.resolvingSymlinksInPath()
            let isAlias = (try? real.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) ?? true
            return .file(url.standardizedFileURL,
                         opens: !isDirectory.boolValue && !isAlias
                             && openableExtensions.contains(real.pathExtension.lowercased()))
        }
        return .missing
    }

    /// Opens a reference, checking it again as it is now: the file may have changed since its
    /// row was drawn. A file that can't be opened is shown in the Finder.
    @MainActor static func open(_ reference: String, workingDirectory: String) {
        switch target(of: reference, workingDirectory: workingDirectory) {
        case .web(let url):
            NSWorkspace.shared.open(url)
        case .file(let url, let opens):
            if !opens || !NSWorkspace.shared.open(url.resolvingSymlinksInPath()) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case .missing:
            NSSound.beep()
        }
    }

    private static func systemPrompt(initials who: String) -> String {
        """
        You answer one question from \(who), the human owner of an issue tracker, about a \
        question or decision an issue puts to them. The issues are written by AI coding agents \
        and can be long and dense. You see only this issue's text and the ids and titles of the \
        issues linked to it. You cannot open files or other issues.

        \(who) often asks because the item mentions something, such as "the design note", \
        without saying what or where it is. Find what it refers to elsewhere in the issue.

        - answer: one to three plain, short sentences. Name the document and say what makes you \
        think it is the one. If the issue does not say, say so plainly; do not guess. If a linked \
        issue, such as the parent, looks likely to have it, name that issue by id as the place \
        to look.
        - documents: the files or web pages that answer the question, most likely first. Empty \
        when the issue names none; do not list every file it mentions.
        - reference: the file path or web address copied exactly from the issue text, in its \
        fullest form there, with no backticks or other markup around it.
        - reason: a few words on what the document is.
        """
    }

    private static let schema: [String: Any] = [
        "type": "object",
        "properties": [
            "answer": ["type": "string"],
            "documents": [
                "type": "array",
                "items": [
                    "type": "object",
                    "properties": ["reference": ["type": "string"], "reason": ["type": "string"]],
                    "required": ["reference", "reason"],
                    "additionalProperties": false,
                ] as [String: Any],
            ] as [String: Any],
        ],
        "required": ["answer", "documents"],
        "additionalProperties": false,
    ]

    static func ask(_ question: String, about item: ReviewItem, detail d: BeadsIssueDetail, initials: String,
                    model: String, effort: String, maxTokens: Int, apiKey: String) async throws -> QuickChatAnswer {
        let sections = reviewSections(d)
        let linked = ((d.dependencies ?? []) + (d.dependents ?? []))
            .map { "\($0.id) | \($0.dependencyType ?? "linked") | \($0.title)" }
        var parts = ["Issue: \(d.title)"]
        parts += sections.map { "<section name=\"\($0.0)\">\n\($0.1)\n</section>" }
        if !linked.isEmpty { parts.append("<linked_issues>\n\(linked.joined(separator: "\n"))\n</linked_issues>") }
        parts.append("<item section=\"\(item.section)\">\n\(item.quote)\n</item>")
        if let title = item.title { parts.append("The item as \(initials) sees it: \(title) \(item.context ?? "")") }
        parts.append("<question>\n\(question)\n</question>")

        let (parsed, timing) = try await AnthropicReview.structured(
            recordID: "\(d.id)-ask", task: "answer this question", retry: "ask again", logCategory: "ask",
            answerKey: "answer", system: systemPrompt(initials: initials), user: parts.joined(separator: "\n\n"),
            schema: schema, model: model, effort: effort, maxTokens: maxTokens, apiKey: apiKey)
        BTLog.log("\(d.id) \(timing.logLine)", category: "ask")

        func str(_ any: Any?) -> String { ((any as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let sent = ([d.title] + sections.map(\.1)).joined(separator: "\n")
        var seen = Set<String>()
        let documents = (parsed["documents"] as? [[String: Any]] ?? []).compactMap { doc -> QuickChatAnswer.Document? in
            let reference = str(doc["reference"]).trimmingCharacters(in: CharacterSet(charactersIn: "`"))
            guard !reference.isEmpty, seen.insert(reference).inserted else { return nil }
            guard sent.contains(reference) else {
                BTLog.log("\(d.id) dropped a document that is not in the issue: \(reference)", category: "ask")
                return nil
            }
            return .init(reference: reference, reason: str(doc["reason"]))
        }
        return QuickChatAnswer(text: str(parsed["answer"]), documents: documents)
    }
}

// MARK: - View

/// Under a Needs-you item: a question about it, then Claude's answer and the documents it found.
struct QuickChatPanel: View {
    let item: ReviewItem
    let detail: BeadsIssueDetail
    let workingDirectory: String
    let initials: String
    let onClose: () -> Void

    @State private var question = QuickChat.defaultQuestion
    @State private var answer: QuickChatAnswer? = nil
    @State private var error: String? = nil
    @State private var askTask: Task<Void, Never>? = nil
    @State private var started = Date()
    @FocusState private var focused: Bool

    private var isBlank: Bool { question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("Ask about this", text: $question)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .disabled(askTask != nil)
                    .onSubmit(ask)
                    .onExitCommand(perform: onClose)
                if askTask != nil {
                    Button("Stop") { askTask?.cancel(); askTask = nil }
                } else {
                    Button("Ask", action: ask)
                        .disabled(isBlank)
                        .help("Send the issue and this question to Claude (Return)")
                }
                Button(action: onClose) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Close")
                    .help("Close (Esc)")
            }
            .controlSize(.small)
            if askTask != nil {
                HStack(spacing: 4) {
                    ProgressView().scaleEffect(0.5).frame(width: 16, height: 12)
                    TimelineView(.periodic(from: started, by: 1)) { context in
                        Text("Asking Claude\u{2026} \(max(0, Int(context.date.timeIntervalSince(started)))) s")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let answer {
                Text(answer.text).font(.callout)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                ForEach(answer.documents, id: \.self) { documentRow($0) }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.purple.opacity(0.06)))
        .onAppear { focused = true }
        .onDisappear { askTask?.cancel(); askTask = nil }
    }

    private func documentRow(_ document: QuickChatAnswer.Document) -> some View {
        let target = QuickChat.target(of: document.reference, workingDirectory: workingDirectory)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "doc.text").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(document.reference)
                    .font(.system(.callout, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Text(target == .missing ? "\(document.reason) (not found in this repository folder)" : document.reason)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            switch target {
            case .web(let url):
                Button("Open") { open(document) }.help(url.absoluteString)
            case .file(let url, let opens):
                if opens { Button("Open") { open(document) }.help(url.path) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.help(url.path)
            case .missing:
                EmptyView()
            }
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(document.reference, forType: .string)
            }
            .help("Copy the path or address")
        }
        .buttonStyle(.link)
        .font(.caption)
    }

    private func open(_ document: QuickChatAnswer.Document) {
        QuickChat.open(document.reference, workingDirectory: workingDirectory)
    }

    private func ask() {
        guard askTask == nil, !isBlank else { return }
        guard let apiKey = AnthropicKeychain.load() else {
            error = "Add an Anthropic API key in Review settings (the gear on the review bar) to ask Claude."
            return
        }
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let item = item, d = detail, who = initials
        let model = AnthropicReview.model, effort = AnthropicReview.effort, maxTokens = AnthropicReview.maxTokens
        error = nil
        answer = nil
        started = Date()
        askTask = Task { @MainActor in
            do {
                let result = try await QuickChat.ask(text, about: item, detail: d, initials: who, model: model,
                                                     effort: effort, maxTokens: maxTokens, apiKey: apiKey)
                guard !Task.isCancelled else { return }   // Stop has already cleared askTask
                answer = result
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            askTask = nil
        }
    }
}
