// BeadsEventsWatcher.swift
// Owns the lifecycle of a `bd events tail --follow` subprocess for one open
// workspace: enables the events journal, streams JSON-lines output, delivers
// decoded journal events in order to its WorkspaceStore, tracks per-workspace
// checkpoints, and exposes a Live/Manual health flag + one-time "Live updates
// enabled" toast.

import Foundation
import AppKit

// MARK: - Event record decoding

/// One `bd events tail` JSON-line record. Every op carries `issue`, the full snapshot of
/// `issue_id` after the mutation (no `parent`/counts; WorkspaceStore derives those from
/// its edge set). `dep_add`/`dep_remove` also carry `dep` naming the other end of the edge,
/// and `comment` carries the new comment.
struct JournalEvent: Decodable {
    struct Dep: Decodable {
        let kind: String
        let target: String
    }
    struct Comment: Decodable {
        let id: String
        let text: String
    }
    let seq: Int
    let ts: String       // RFC3339 UTC, second resolution ("2026-10-28T12:17:08Z")
    let op: String       // create, update, close, reopen, claim, comment, dep_add, dep_remove, delete, ...
    let issueID: String
    let issue: StoredIssue?
    let dep: Dep?
    let comment: Comment?
    enum CodingKeys: String, CodingKey {
        case seq, ts, op, issue, dep, comment
        case issueID = "issue_id"
    }
}

/// Shape of the JSON error line emitted when the requested `--since` checkpoint
/// has been pruned from the journal (retention exceeded).
private struct EventsTruncationError: Decodable {
    let code: String
    let error: String?
    let floor: Int?
    let head: Int?
    let since: Int?
}

/// One decoded line of tail output.
private enum TailRecord {
    case event(JournalEvent)
    case truncated(EventsTruncationError)

    /// Safe to call off the main actor. Nil (and logged) when the line is neither.
    static func decode(_ line: String) -> TailRecord? {
        let data = Data(line.utf8)
        let decoder = JSONDecoder()
        do {
            return .event(try decoder.decode(JournalEvent.self, from: data))
        } catch {
            // Tried second: a truncation error has no `seq`, so it never decodes as an event.
            if let trunc = try? decoder.decode(EventsTruncationError.self, from: data),
               trunc.code == "events_journal_truncated" {
                return .truncated(trunc)
            }
            BTLog.log("failed to decode tail line as JournalEvent or truncation error (\(error)), raw line: \(line.prefix(300))", category: "events")
            return nil
        }
    }
}

// MARK: - Process registry

/// App-wide record of every live `bd events tail` process, so they can all be
/// terminated on app quit (`AppDelegate.applicationWillTerminate`) — `deinit` never
/// runs at quit, which left tail processes running after the app exited (bt-elk).
/// Lock-protected rather than MainActor-isolated so `deinit` can unregister too.
final class TailProcessRegistry: @unchecked Sendable {
    static let shared = TailProcessRegistry()
    private let lock = NSLock()
    private var processes: [String: Process] = [:]

    func register(_ process: Process, for owner: String) {
        lock.lock(); defer { lock.unlock() }
        processes[owner] = process
    }

    func unregister(_ owner: String) {
        lock.lock(); defer { lock.unlock() }
        processes[owner] = nil
    }

    func terminateAll() {
        lock.lock()
        let all = processes
        processes = [:]
        lock.unlock()
        for (owner, p) in all where p.isRunning {
            BTLog.log("[\(owner)] terminateAll: terminating pid=\(p.processIdentifier)", category: "events")
            p.terminationHandler = nil
            p.terminate()
        }
    }
}

/// Resumes a continuation exactly once, whichever of several racing tasks gets there first.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
    /// Returns true if this call was the one that resumed.
    @discardableResult
    func resume() -> Bool {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume()
        return c != nil
    }
}

/// Splits a byte stream into UTF-8 lines, buffering any trailing partial line. Only
/// touched from one FileHandle's readability callbacks, which are serial.
private final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()

    func append(_ chunk: Data) -> [String] {
        buffer.append(chunk)
        var lines: [String] = []
        while let range = buffer.range(of: Data([0x0A])) {
            let lineData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
            buffer.removeSubrange(buffer.startIndex..<range.upperBound)
            if let line = String(data: lineData, encoding: .utf8),
               !line.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.append(line)
            }
        }
        return lines
    }
}

// MARK: - BeadsEventsWatcher

/// One instance per open workspace, owned by its WorkspaceStore (shared by every
/// window showing that workspace), so its lifetime tracks the store's.
@MainActor
final class BeadsEventsWatcher: ObservableObject {
    /// Short unique ID for this instance, included in all log lines so multiple
    /// windows/instances can be distinguished when their logs interleave in the
    /// shared diagnostic log file.
    private let instanceID = String(UUID().uuidString.prefix(8))
    /// True when the tail process for the current workspace is running and healthy.
    @Published private(set) var isLive: Bool = false
    /// Transient toast/banner text (nil = no toast currently shown).
    @Published var toastMessage: String? = nil

    private var process: Process?
    /// Consumes the current process's decoded stdout records on the main actor, in order.
    private var lineConsumer: Task<Void, Never>?
    private var stderrBuffer = Data()
    private var workingDirectory: String = ""
    private var intentionallyStopped = false
    /// Bumped by every start()/stop(). Async work (journal enable, retries) captures the
    /// value it was started under and bails if it no longer matches, so an in-flight
    /// start() superseded by a newer one can't spawn a second, orphaned tail process.
    private var generation = 0
    /// Tails that failed since one last worked (see `markHealthy`).
    private var consecutiveFailures = 0
    /// How long a tail must stay up to count as working when no events arrive. bd gives up
    /// on an unreachable server in about a second, but takes 30 if one accepts the connection
    /// and never answers.
    private static let healthyAfter: TimeInterval = 35
    private var onEvent: ((JournalEvent) -> Void)?
    private var onResync: (() -> Void)?

    /// Workspace paths already shown the "Live updates enabled" toast this app launch.
    /// In-memory only (not persisted), shared across all watcher instances/windows,
    /// so it's tracked once per launch rather than once per window.
    private static var notifiedWorkspaces = Set<String>()

    private static let checkpointsKey = "eventsCheckpoints"

    // MARK: Checkpoint persistence (UserDefaults dictionary keyed by workspace path)

    private static func checkpoint(for path: String) -> Int? {
        let dict = UserDefaults.standard.dictionary(forKey: checkpointsKey) as? [String: Int]
        return dict?[path]
    }

    private static func setCheckpoint(_ seq: Int, for path: String) {
        var dict = (UserDefaults.standard.dictionary(forKey: checkpointsKey) as? [String: Int]) ?? [:]
        dict[path] = seq
        UserDefaults.standard.set(dict, forKey: checkpointsKey)
    }

    /// The newest seq received but not yet saved. Saving rewrites the whole UserDefaults
    /// dictionary (~1.3 ms), so a replay of thousands of events must not save one by one.
    /// If the app quits before a save, those events are replayed and skipped as older than
    /// the store's baseline.
    private var unsavedCheckpoint: (seq: Int, path: String)?
    private static let checkpointSaveDelay: TimeInterval = 0.5

    private func scheduleCheckpoint(_ seq: Int) {
        let alreadyScheduled = unsavedCheckpoint != nil
        unsavedCheckpoint = (seq, workingDirectory)
        guard !alreadyScheduled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.checkpointSaveDelay) { [weak self] in
            self?.saveCheckpoint()
        }
    }

    private func saveCheckpoint() {
        guard let (seq, path) = unsavedCheckpoint else { return }
        unsavedCheckpoint = nil
        Self.setCheckpoint(seq, for: path)
    }

    // MARK: Lifecycle

    /// Enable the events journal (fire-and-forget; failure is swallowed since the
    /// fallback path below handles it) and start tailing for the given workspace.
    /// `onEvent` receives every journal record after the stored checkpoint, in seq order.
    /// `onResync` fires when events were lost (journal truncated past the checkpoint), so
    /// the consumer must re-read the workspace.
    func start(workingDirectory: String,
               onEvent: @escaping (JournalEvent) -> Void,
               onResync: @escaping () -> Void) {
        // Check for an empty workspace path BEFORE tearing anything down. Diagnosed:
        // a spurious re-invocation of start() with an empty workingDirectory (e.g. from
        // a transient/stale value briefly reported by the caller) was previously calling
        // stop() unconditionally first, silently killing an already-running healthy
        // watcher, then bailing out via this guard without restarting it — root cause of
        // the app always launching in "Manual" mode. Guarding first makes this immune to
        // spurious empty-path calls regardless of their origin.
        guard !workingDirectory.isEmpty else { return }
        stop()  // tear down any previous process (different workspace / restart)
        self.workingDirectory = workingDirectory
        self.onEvent = onEvent
        self.onResync = onResync
        self.intentionallyStopped = false
        self.consecutiveFailures = 0
        let gen = generation

        BTLog.log("[\(instanceID)] start() workingDirectory=\(workingDirectory)", category: "events")
        let id = instanceID
        Task.detached(priority: .utility) {
            // NOTE: `BeadsRunner.enableEventsJournal` uses a *blocking* stdout read
            // (`readDataToEndOfFile()`) under the hood. If the underlying `bd` command
            // triggers Dolt's `dolt.auto-start` to spin up a background/daemon server
            // process that inherits our pipe's write-end file descriptor, that read can
            // block forever (the pipe never sees EOF while the daemon keeps it open) —
            // this exact scenario was diagnosed as the root cause of the watcher getting
            // permanently stuck before ever reaching beginTailing(). Race it against a
            // timeout so a hang here can never block real-time sync from starting.
            //
            // Both racers are unstructured tasks resuming a shared continuation: a task
            // group can't be used here because withTaskGroup waits for every child before
            // returning (cancelAll() can't interrupt a blocking read), which made the
            // timeout ineffective.
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let once = ResumeOnce(cont)
                Task.detached(priority: .utility) {
                    do {
                        try BeadsRunner.enableEventsJournal(workingDirectory: workingDirectory)
                        BTLog.log("[\(id)] enableEventsJournal OK", category: "events")
                    } catch {
                        BTLog.log("[\(id)] enableEventsJournal FAILED: \(error)", category: "events")
                    }
                    once.resume()
                }
                Task.detached(priority: .utility) {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if once.resume() {   // false if the real call already finished
                        BTLog.log("[\(id)] enableEventsJournal TIMED OUT after 5s — proceeding to tail anyway (see BTLog.swift doc comment / memory notes on pipe-deadlock root cause)", category: "events")
                    }
                }
            }
            await self.beginTailing(generation: gen)
        }
    }

    /// Terminate the tail process (SIGTERM) and stop retrying. Call on workspace
    /// change (start() calls this internally to tear down the previous workspace's
    /// process) to avoid leaking subprocesses.
    ///
    /// NOT driven by `.onDisappear` — SwiftUI can fire that on a transient view
    /// teardown/recreate during initial layout, which would stop the watcher before its
    /// in-flight `start()` ever completes (diagnosed root cause of the app always
    /// launching in "Manual" mode). WorkspaceStore calls stop() when the last window
    /// showing its workspace closes or switches away; `deinit` below is a backstop, and
    /// TailProcessRegistry covers app quit.
    func stop() {
        BTLog.log("[\(instanceID)] stop() called, workingDirectory=\(workingDirectory)", category: "events")
        intentionallyStopped = true
        generation += 1
        terminateProcess()
        isLive = false
    }

    deinit {
        // Best-effort process cleanup on true deallocation only (see stop() doc comment
        // above for why this isn't done via .onDisappear). Not actor-isolated; avoid
        // touching @Published/MainActor-isolated state here.
        process?.terminationHandler = nil
        process?.terminate()
        TailProcessRegistry.shared.unregister(instanceID)
    }

    private func terminateProcess() {
        saveCheckpoint()
        (process?.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        (process?.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        process?.terminationHandler = nil
        process?.terminate()
        process = nil
        lineConsumer?.cancel()
        lineConsumer = nil
        TailProcessRegistry.shared.unregister(instanceID)
    }

    // MARK: Tailing

    private func beginTailing(generation gen: Int) async {
        guard !intentionallyStopped, gen == generation else {
            BTLog.log("[\(instanceID)] beginTailing: bailing early, intentionallyStopped=\(intentionallyStopped) generation \(gen) vs \(generation) (stopped or superseded)", category: "events")
            return
        }
        let dir = workingDirectory
        // With no stored checkpoint we start from --since 0 and replay the journal (there's
        // no cheap "current head" query). WorkspaceStore skips replayed events older than
        // its baseline, and decoding happens off the main actor, so a long replay
        // doesn't stall the app.
        let since = Self.checkpoint(for: dir) ?? 0
        BTLog.log("[\(instanceID)] beginTailing dir=\(dir) since=\(since)", category: "events")
        spawnTailProcess(since: since)
    }

    private func spawnTailProcess(since: Int) {
        guard !intentionallyStopped else { return }
        // Never let a previous process be overwritten (and so orphaned) by a new one.
        terminateProcess()
        let dir = workingDirectory
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        // Without --json, a pruned checkpoint is reported only as text on stderr (bt-bw1).
        // Event lines are the same either way.
        p.arguments = ["bd", "events", "tail", "--since", String(since), "--follow", "--json"]
        p.environment = BeadsRunner.pathHelperEnvironment()
        if !dir.isEmpty { p.currentDirectoryURL = URL(fileURLWithPath: dir) }
        BTLog.log("[\(instanceID)] spawnTailProcess args=\(p.arguments ?? []) dir=\(dir)", category: "events")

        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        stderrBuffer = Data()

        // Stream stdout incrementally (unlike other BeadsRunner calls which wait for
        // full completion) since --follow never terminates on its own.
        //
        // Lines are split and decoded here, on the handle's own serial callback thread (a
        // first launch can replay up to 100k events), and passed a chunk at a time through
        // an AsyncStream to a single main-actor consumer, which keeps them in order.
        // (Hopping each chunk to the main actor with its own `Task` does not guarantee
        // order: chunks were reassembled out of order, producing undecodable half-records -
        // harmless while events were only refresh signals, but the store now applies each
        // event's payload.)
        let (batches, continuation) = AsyncStream<[TailRecord]>.makeStream()
        let splitter = LineSplitter()
        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { continuation.finish(); return }
            let records = splitter.append(chunk).compactMap(TailRecord.decode)
            if !records.isEmpty { continuation.yield(records) }
        }
        lineConsumer = Task { @MainActor [weak self] in
            for await batch in batches {
                for record in batch {
                    // Checked per record: a truncation error cancels this task mid-batch.
                    guard let self, !Task.isCancelled else { return }
                    self.handle(record)
                }
            }
        }
        // Accumulate stderr (previously drained/discarded) so we can log it if the
        // process exits unexpectedly — this is our main diagnostic signal for spawn
        // failures that aren't visible any other way (see BTLog.swift doc comment).
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty, let self else { return }
            Task { @MainActor in self.stderrBuffer.append(chunk) }
        }

        p.terminationHandler = { [weak self] proc in
            guard let self else { return }
            Task { @MainActor in
                // After a truncation bd exits by itself, and its exit can arrive once the tail
                // that replaced it is running. That one must not be taken for the one that ended.
                guard self.process === proc else { return }
                self.handleProcessTermination(status: proc.terminationStatus)
            }
        }

        do {
            try p.run()
            process = p
            TailProcessRegistry.shared.register(p, for: instanceID)
            BTLog.log("spawnTailProcess OK pid=\(p.processIdentifier)", category: "events")
            // Launching proves little: bd starts, then exits if it can't reach the database. A
            // first try is shown as Live at once, but a retry must work first (bt-0qs).
            if consecutiveFailures == 0 {
                isLive = true
                maybeShowFirstEnableToast()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.healthyAfter) { [weak self, weak p] in
                guard let self, let p, self.process === p else { return }
                self.markHealthy()
            }
        } catch {
            process = nil
            isLive = false
            BTLog.log("spawnTailProcess THREW: \(error)", category: "events")
            registerFailureAndRetry()
        }
    }

    /// The tail works: it delivered an event, or has stayed up for a while.
    private func markHealthy() {
        guard consecutiveFailures > 0 || !isLive else { return }
        BTLog.log("[\(instanceID)] tail working again after \(consecutiveFailures) failure(s)", category: "events")
        consecutiveFailures = 0
        isLive = true
        maybeShowFirstEnableToast()
    }

    private func handle(_ record: TailRecord) {
        switch record {
        case .event(let event):
            // An event can still be read just after its tail has exited.
            if process != nil { markHealthy() }
            scheduleCheckpoint(event.seq)
            onEvent?(event)
        case .truncated(let trunc):
            handleTruncation(trunc)
        }
    }

    private func handleTruncation(_ trunc: EventsTruncationError) {
        showToast("Reconnected \u{2014} refreshing workspace")
        onResync?()

        terminateProcess()
        isLive = false
        consecutiveFailures = 0   // bd answered, so its exit wasn't a failure

        if let head = trunc.head {
            // Resume following from the reported head rather than replaying full history.
            Self.setCheckpoint(head, for: workingDirectory)
            spawnTailProcess(since: head)
        } else {
            // No reliable head value in the payload — fall back to manual-refresh mode
            // for this workspace session (today's existing behavior).
            intentionallyStopped = true
        }
    }

    private func handleProcessTermination(status: Int32) {
        let stderrText = String(data: stderrBuffer, encoding: .utf8) ?? "<undecodable>"
        BTLog.log("process terminated status=\(status) intentionallyStopped=\(intentionallyStopped) stderr=\(stderrText.isEmpty ? "<empty>" : stderrText)", category: "events")
        guard !intentionallyStopped else { return }
        process = nil
        TailProcessRegistry.shared.unregister(instanceID)
        isLive = false
        registerFailureAndRetry()
    }

    /// Seconds to wait before the next try: 1.5, doubling up to a minute.
    nonisolated static func retryDelay(afterFailures failures: Int) -> TimeInterval {
        min(60, 1.5 * pow(2, Double(failures - 1)))
    }

    /// Never gives up, so live updates return by themselves once bd works again, such as when
    /// its server comes back. Until then the workspace is in Manual.
    private func registerFailureAndRetry() {
        consecutiveFailures += 1
        let delay = Self.retryDelay(afterFailures: consecutiveFailures)
        BTLog.log("[\(instanceID)] tail failed \(consecutiveFailures) time(s) in a row, retrying in \(delay)s", category: "events")
        let dir = workingDirectory
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.workingDirectory == dir, self.generation == gen, !self.intentionallyStopped else { return }
            // Already replaced: the exit arrived before the truncation record that explains it.
            guard self.process == nil else { return }
            let since = Self.checkpoint(for: dir) ?? 0
            self.spawnTailProcess(since: since)
        }
    }

    private func maybeShowFirstEnableToast() {
        let dir = workingDirectory
        guard !Self.notifiedWorkspaces.contains(dir) else { return }
        Self.notifiedWorkspaces.insert(dir)
        showToast("Live updates enabled for this workspace.")
    }

    private func showToast(_ message: String) {
        toastMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.toastMessage == message { self?.toastMessage = nil }
        }
    }
}
