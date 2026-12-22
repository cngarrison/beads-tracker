// BeadsRunner.swift
// CLI interaction layer — all `bd` subprocess calls.

import AppKit

// MARK: - Beads Runner

enum BeadsRunner {

    // MARK: Create

    static func create(
        title: String, description: String, type: IssueType, customType: String = "", priority: Priority,
        assignee: String, labels: String, externalRef: String,
        designNotes: String, acceptanceCriteria: String, dependencies: String,
        notes: String = "", parent: String = "",
        workingDirectory: String
    ) throws -> String {
        var args = ["bd", "create"]
        args += ["--title", title]
        args += ["--type", customType.isEmpty ? type.rawValue : customType]
        args += ["--priority", priority.rawValue]
        if !description.isEmpty        { args += ["--description", description] }
        if !assignee.isEmpty           { args += ["--assignee", assignee] }
        if !labels.isEmpty             { args += ["--labels", labels] }
        if !externalRef.isEmpty        { args += ["--external-ref", externalRef] }
        if !designNotes.isEmpty        { args += ["--design", designNotes] }
        if !acceptanceCriteria.isEmpty { args += ["--acceptance", acceptanceCriteria] }
        // "type:id" entries, comma separated; spaces after commas are trimmed, not passed to bd.
        let deps = dependencies.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: ",")
        if !deps.isEmpty               { args += ["--deps", deps] }
        if !notes.isEmpty              { args += ["--notes", notes] }
        if !parent.isEmpty             { args += ["--parent", parent] }

        let (stdout, stderr, status) = try run(args, in: workingDirectory)
        if status != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout.trimmingCharacters(in: .whitespacesAndNewlines) : msg)
        }
        let combined = stdout + stderr
        let pat = #"Created issue:\s+(\S+)"#
        if let re = try? NSRegularExpression(pattern: pat),
           let m  = re.firstMatch(in: combined, range: NSRange(combined.startIndex..., in: combined)),
           let r  = Range(m.range(at: 1), in: combined) {
            return String(combined[r])
        }
        return "(created)"
    }

    // MARK: Issue types

    /// The types `bd create --type` accepts in this workspace: the core types plus any custom
    /// ones (`types.custom`, from `bd config` or `.beads/config.yaml`), as `bd types --json`
    /// reports them. System types (message, gate, ...) are left out. Empty if bd fails.
    static func availableTypes(workingDirectory: String) -> [String] {
        guard let (stdout, _, status) = try? run(["bd", "types", "--json"], in: workingDirectory), status == 0,
              let data = try? unwrapJSONEnvelope(Data(stdout.utf8)),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let core = (obj["core_types"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        let custom = obj["custom_types"] as? [String] ?? []
        return core + custom.filter { !core.contains($0) }
    }

    // MARK: List

    /// Runs `bd list --json --limit 0 <extraArgs>` (full rows, including free text and each
    /// row's `dependencies`). Returns a progress stream (running issue count) and a background
    /// task resolving to the JSON payload (envelope unwrapped); WorkspaceStore decodes it.
    /// Consume the stream on the main actor to update UI, then await the task for the final result.
    static func listWithProgress(workingDirectory: String, extraArgs: [String] = []) -> (AsyncStream<Int>, Task<Data, Error>) {
        let (stream, continuation) = AsyncStream<Int>.makeStream()
        let bgTask = Task.detached(priority: .userInitiated) {
            defer { continuation.finish() }
            return try BeadsRunner.listInternal(workingDirectory: workingDirectory, extraArgs: extraArgs) { count in
                continuation.yield(count)
            }
        }
        return (stream, bgTask)
    }

    private static func listInternal(workingDirectory: String, extraArgs: [String] = [], onProgress: @escaping (Int) -> Void) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["bd", "list"] + extraArgs + ["--json", "--limit", "0"]
        p.environment = pathHelperEnvironment()
        if !workingDirectory.isEmpty { p.currentDirectoryURL = URL(fileURLWithPath: workingDirectory) }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError  = err

        // Read stdout in chunks via readabilityHandler, counting issue objects as they arrive.
        // Each issue in `bd list --json` output has exactly one top-level "id": key.
        var stdoutData = Data()
        var issueCount = 0
        let stdoutDone = DispatchSemaphore(value: 0)
        out.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                stdoutDone.signal()
                return
            }
            stdoutData.append(chunk)
            if let s = String(data: chunk, encoding: .utf8) {
                let delta = s.components(separatedBy: "\"id\":").count - 1
                if delta > 0 { issueCount += delta; onProgress(issueCount) }
            }
        }

        // Read stderr concurrently to prevent pipe-buffer deadlock.
        var stderrData = Data()
        let stderrDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            stderrData = err.fileHandleForReading.readDataToEndOfFile()
            stderrDone.signal()
        }

        try p.run()
        stdoutDone.wait()
        p.waitUntilExit()
        stderrDone.wait()

        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
        if p.terminationStatus != 0 {
            var msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if p.terminationStatus == 127 || msg.contains("command not found") {
                msg = enrichCommandNotFound(msg)
            } else {
                msg = enrichSchemaError(msg)
            }
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
        return try unwrapJSONEnvelope(stdoutData)
    }

    // MARK: Show (plain text — used by IssueDetailSheet)

    static func show(id: String, workingDirectory: String) throws -> String {
        let (stdout, stderr, status) = try run(["bd", "show", id], in: workingDirectory)
        if status != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
        return stdout
    }

    // MARK: Show Detail (JSON — used by IssueEditSheet for pre-populating the form)

    static func showDetail(id: String, workingDirectory: String) throws -> BeadsIssueDetail {
        let (stdout, stderr, status) = try run(["bd", "show", "--json", "--include-comments", id], in: workingDirectory)
        if status != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
        let unwrapped = try unwrapJSONEnvelope(Data(stdout.utf8))
        let results = try JSONDecoder().decode([BeadsIssueDetail].self, from: unwrapped)
        guard let first = results.first else {
            throw BeadsError.commandFailed("No detail returned for issue \(id)")
        }
        return first
    }

    // MARK: Update

    /// Saves the edit form. `original` is the field state when the form was loaded; only fields
    /// that differ from it are sent, so a save doesn't undo changes made elsewhere since.
    static func update(id: String, fields: IssueFormFields, original: IssueFormFields, workingDirectory: String) throws {
        var fields = fields
        if fields.notes != original.notes {
            // Replacing notes needs --force, which would silently drop a reply or an agent's
            // note added while the form was open. Checked before anything is written.
            let current = try showDetail(id: id, workingDirectory: workingDirectory).notes ?? ""
            if current == fields.notes {
                fields.notes = original.notes   // already saved by an earlier, partly failed Save
            } else if current != original.notes {
                throw BeadsError.commandFailed("Nothing was saved: the notes have changed since you opened this issue. "
                    + "Copy your version of the notes, then cancel and open the issue again to add it.")
            }
        }
        for flags in updateFlags(fields: fields, original: original) {
            try update(id: id, flags: flags, workingDirectory: workingDirectory)
        }
    }

    /// The flags of each `bd update` that saving the form takes; none when nothing has changed.
    static func updateFlags(fields: IssueFormFields, original: IssueFormFields) -> [[String]] {
        var flags: [String] = []
        func add(_ flag: String, _ value: String, _ old: String) {
            if value != old { flags += [flag, value] }   // an empty value clears the field
        }
        add("--title",       fields.title,              original.title)
        add("--type",        fields.typeName,           original.typeName)
        add("--priority",    fields.priority.rawValue,  original.priority.rawValue)
        add("--description", fields.description,        original.description)
        add("--assignee",    fields.assignee,           original.assignee)
        add("--design",      fields.designNotes,        original.designNotes)
        add("--acceptance",  fields.acceptanceCriteria, original.acceptanceCriteria)

        func labels(_ text: String) -> [String] {
            text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let newLabels = labels(fields.labels)
        if newLabels != labels(original.labels) {
            // An empty --set-labels removes them all.
            for label in newLabels.isEmpty ? [""] : newLabels { flags += ["--set-labels", label] }
        }
        // Note: --external-ref and --deps are intentionally omitted since
        // we cannot pre-populate them from the JSON response and would wipe existing data.

        var commands = flags.isEmpty ? [] : [flags]
        // Notes go on their own: --force would also override bd's claim and close checks.
        if fields.notes.isEmpty, !original.notes.isEmpty {
            commands.append(["--clear-notes"])
        } else if fields.notes != original.notes {
            commands.append(original.notes.isEmpty ? ["--notes", fields.notes] : ["--notes", fields.notes, "--force"])
        }
        return commands
    }

    // MARK: Update Flags

    /// `bd update <id> <flags>`, for one change at a time (e.g. `["--priority", "1"]`).
    static func update(id: String, flags: [String], workingDirectory: String) throws {
        let (stdout, stderr, status) = try run(["bd", "update", id] + flags, in: workingDirectory)
        if status != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
    }

    // MARK: Append Notes

    /// Append text to an issue's notes (`bd update --append-notes` adds it on a new line).
    static func appendNotes(id: String, text: String, workingDirectory: String) throws {
        let (stdout, stderr, status) = try run(["bd", "update", id, "--append-notes", text], in: workingDirectory)
        if status != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
    }

    // MARK: Add Comment

    static func addComment(id: String, text: String, workingDirectory: String) throws {
        let (stdout, stderr, status) = try run(["bd", "comments", "add", id, text], in: workingDirectory)
        if status != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
    }

    // MARK: Add Dependency

    static func addDependency(issueID: String, depID: String, type depType: String, workingDirectory: String) throws {
        var args = ["bd", "link", issueID, depID]
        if !depType.isEmpty && depType != "blocks" { args += ["--type", depType] }
        let (stdout, stderr, status) = try run(args, in: workingDirectory)
        if status != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
    }

    // MARK: Remove Dependency

    static func removeDependency(issueID: String, depID: String, workingDirectory: String) throws {
        let (stdout, stderr, status) = try run(["bd", "dep", "remove", issueID, depID], in: workingDirectory)
        if status != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
    }

    // MARK: Claim

    static func claim(id: String, workingDirectory: String) throws {
        let (stdout, stderr, status) = try run(["bd", "update", id, "--claim"], in: workingDirectory)
        if status != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
    }

    // MARK: Close

    static func close(id: String, reason: String = "", workingDirectory: String) throws {
        let args = ["bd", "close", id] + (reason.isEmpty ? [] : ["--reason", reason])
        let (stdout, stderr, status) = try run(args, in: workingDirectory)
        if status != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
    }

    // MARK: Set Due Date

    static func setDue(id: String, due: String, workingDirectory: String) throws {
        let (stdout, stderr, exitCode) = try run(["bd", "update", id, "--due", due], in: workingDirectory)
        if exitCode != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
    }

    // MARK: Set Defer Date

    static func setDefer(id: String, deferUntil: String, workingDirectory: String) throws {
        let (stdout, stderr, exitCode) = try run(["bd", "update", id, "--defer", deferUntil], in: workingDirectory)
        if exitCode != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
    }

    // MARK: Set Status

    static func setStatus(id: String, status: String, workingDirectory: String) throws {
        let (stdout, stderr, exitCode) = try run(["bd", "update", id, "--status", status], in: workingDirectory)
        if exitCode != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
    }

    // MARK: Events Journal (real-time sync — see BeadsEventsWatcher)

    /// Enables the workspace-local events journal (idempotent; safe to call every
    /// time a workspace is opened). Callers should treat failure as non-fatal —
    /// BeadsEventsWatcher falls back to manual-refresh mode when this fails.
    static func enableEventsJournal(workingDirectory: String) throws {
        let (stdout, stderr, status) = try run(["bd", "config", "set", "events-journal", "true"], in: workingDirectory)
        if status != 0 {
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw BeadsError.commandFailed(msg.isEmpty ? stdout : msg)
        }
    }

    // MARK: - JSON Envelope Handling

    /// Detects and unwraps the `BD_JSON_ENVELOPE=1` / bd v2.0 uniform JSON envelope format.
    ///
    /// Legacy `--json` output: object commands emit the payload directly at the top level
    /// (e.g. `{"schema_version":1, ...fields}`), list/array commands emit a raw JSON array.
    /// Envelope format wraps ALL commands uniformly as `{"schema_version":1,"data":<payload>}`
    /// (optionally with a `pagination` key alongside `data` for truncated listings).
    ///
    /// Detection rule: presence of a top-level `data` key indicates envelope format (legacy
    /// object-command output also has `schema_version` but never nests it under `data`, so
    /// checking for `data` specifically — not `schema_version` — is the correct discriminator).
    ///
    /// Returns the unwrapped payload `Data` (contents of `.data` when enveloped, or the
    /// original `data` unchanged when legacy) so downstream `Decodable` types can decode
    /// it exactly as they do today for legacy format. Works whether the payload is an
    /// object or an array.
    static func unwrapJSONEnvelope(_ data: Data) throws -> Data {
        // Only object-shaped top-level JSON can carry a "data" envelope key; a raw JSON
        // array is unambiguously legacy list output already.
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = obj["data"] else {
            return data
        }
        return try JSONSerialization.data(withJSONObject: payload)
    }

    // MARK: Tree (flat → tree)

    /// Nests a flat issue list by `parentID`, preserving input order. A child whose parent
    /// isn't in the list (filtered out, or not fetched) is promoted to a root.
    static func buildTree(_ flat: [BeadsIssue]) -> [BeadsIssue] {
        var nodeMap: [String: BeadsIssue] = [:]
        var childIndex: [String: [String]] = [:]   // parentID → [childID]
        for issue in flat {
            nodeMap[issue.id] = issue
            if let p = issue.parentID { childIndex[p, default: []].append(issue.id) }
        }

        // Recursively attach children
        func build(_ id: String) -> BeadsIssue? {
            guard var node = nodeMap[id] else { return nil }
            let kids = childIndex[id] ?? []
            if !kids.isEmpty { node.children = kids.compactMap { build($0) } }
            return node
        }

        // Roots: no parent, or parent not present in this result set
        let rootIDs = flat.filter { r in
            guard let p = r.parentID else { return true }
            return nodeMap[p] == nil   // orphan → promote to root
        }.map { $0.id }

        return rootIDs.compactMap { build($0) }
    }

    // MARK: Process helper

    /// Detects the Homebrew bin directory on this machine (works on both Intel and Apple Silicon).
    private static func brewBinPath() -> String? {
        let candidates = ["/opt/homebrew/bin", "/usr/local/bin"]   // Apple Silicon first
        return candidates.first { FileManager.default.fileExists(atPath: "\($0)/brew") }
    }

    /// Builds a PATH that includes entries from /etc/paths and /etc/paths.d/*, replicating
    /// what path_helper does for login shells — without needing to spawn one.
    static func pathHelperEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        var dirs: [String] = []

        if let s = try? String(contentsOfFile: "/etc/paths", encoding: .utf8) {
            dirs += s.components(separatedBy: .newlines).filter { !$0.isEmpty }
        }
        if let files = try? FileManager.default.contentsOfDirectory(atPath: "/etc/paths.d") {
            for f in files.sorted() {
                if let s = try? String(contentsOfFile: "/etc/paths.d/\(f)", encoding: .utf8) {
                    dirs += s.components(separatedBy: .newlines).filter { !$0.isEmpty }
                }
            }
        }
        // Append any PATH already in the environment (lowest priority).
        dirs += (env["PATH"] ?? "").components(separatedBy: ":").filter { !$0.isEmpty }

        // Deduplicate, preserving order.
        var seen = Set<String>()
        env["PATH"] = dirs.filter { seen.insert($0).inserted }.joined(separator: ":")

        // Opt in to the bd v2.0 uniform JSON envelope format ahead of it becoming the
        // default, so we catch any issues early. Safety net: unwrapJSONEnvelope() already
        // transparently handles both legacy and enveloped output. Revert by removing this line.
        env["BD_JSON_ENVELOPE"] = "1"

        return env
    }

    /// Wraps a raw error message with remediation steps when a Dolt schema mismatch is detected.
    /// This happens when `bd` is updated but `bd migrate` hasn't been run in the project.
    private static func enrichSchemaError(_ message: String) -> String {
        let indicators = [
            "could not be found in any table in scope",
            "schema_version",
            "is_blocked",
            "depends_on_issue_id",
        ]
        guard indicators.contains(where: { message.contains($0) }) else { return message }
        return """
        \(message)

        This looks like a database schema mismatch — 'bd' may have been updated
        without migrating the local database schema.

        To fix, run in Terminal:

          bd migrate

        If that doesn't resolve it, run the full diagnostic:

          bd doctor --fix
        """
    }

    /// Wraps a raw stderr/stdout message with setup instructions when `bd` cannot be found.
    private static func enrichCommandNotFound(_ message: String) -> String {
        guard message.contains("command not found") || message.contains("No such file or directory") else {
            return message
        }
        let brewBin = brewBinPath() ?? "/opt/homebrew/bin"
        return """
        \(message)

        'bd' was not found in PATH. Run this once in Terminal, then restart the app:

          echo '\(brewBin)' | sudo tee /etc/paths.d/homebrew
        """
    }

    private static func run(_ args: [String], in directory: String) throws -> (String, String, Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = args
        p.environment = pathHelperEnvironment()
        if !directory.isEmpty { p.currentDirectoryURL = URL(fileURLWithPath: directory) }
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError  = err
        try p.run()
        // Read stderr concurrently to prevent pipe-buffer deadlock on large output.
        var stderrData = Data()
        let stderrDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            stderrData = err.fileHandleForReading.readDataToEndOfFile()
            stderrDone.signal()
        }
        let stdoutData = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        stderrDone.wait()
        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
        var stderr = String(data: stderrData, encoding: .utf8) ?? ""
        if p.terminationStatus == 127 || stderr.contains("command not found") {
            stderr = enrichCommandNotFound(stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return (stdout, stderr, p.terminationStatus)
    }
}
