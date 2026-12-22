// BeadsEventsWatcherTests.swift
// The live updates watcher reading canned `bd events tail` output (BeadsEventsWatcher.swift).

import Foundation

@MainActor func beadsEventsWatcherTests() async {
    await asyncTest("BeadsEventsWatcher: 10,000 events arrive in order and the last one is the checkpoint") {
        let run = try WatcherRun(output: [0: (1...10_000).map(event)])
        run.start()
        await waitUntil("10,000 events") { run.received.count >= 10_000 }
        check(run.received == Array(1...10_000), true)   // not the arrays, which are too long to print
        // Saved while running, not only by stop().
        await waitUntil("the checkpoint") { run.checkpoint == 10_000 }
        check(run.resyncs, 0)
        check(run.watcher.isLive, true)
        await run.stop()
        check(run.checkpoint, 10_000)
    }

    await asyncTest("BeadsEventsWatcher: a truncated journal resyncs once and resumes from its head") {
        let run = try WatcherRun(output: [0: [truncated(head: 500)], 500: [event(501)]])
        run.start()
        await waitUntil("the event after the head") { !run.received.isEmpty }
        // Past the first retry (1.5 s): the first tail's exit must not stop or replace the second.
        try await Task.sleep(nanoseconds: 2_000_000_000)
        check(run.received, [501])
        check(run.resyncs, 1)
        check(run.tails, ["0", "500"])
        check(run.watcher.isLive, true)
        await run.stop()
        check(run.checkpoint, 501)
    }

    await asyncTest("BeadsEventsWatcher: a truncation drops the events after it in the same batch") {
        let run = try WatcherRun(output: [0: [event(1), event(2), truncated(head: 500), event(3), event(4)],
                                          500: [event(501)]])
        run.start()
        await waitUntil("the event after the head") { run.received.contains(501) }
        check(run.received, [1, 2, 501])
        check(run.resyncs, 1)
        check(run.tails, ["0", "500"])
        await run.stop()
        check(run.checkpoint, 501)
    }

    await asyncTest("BeadsEventsWatcher: a line that can't be decoded is skipped") {
        let run = try WatcherRun(output: [0: [event(1), "not JSON", #"{"seq": "2"}"#, event(3)]])
        run.start()
        await waitUntil("the last event") { run.received.contains(3) }
        check(run.received, [1, 3])
        check(run.resyncs, 0)
        check(run.watcher.isLive, true)
        await run.stop()
    }

    test("BeadsEventsWatcher: retry delays double up to a minute") {
        check((1...8).map(BeadsEventsWatcher.retryDelay), [1.5, 3, 6, 12, 24, 48, 60, 60])
        check(BeadsEventsWatcher.retryDelay(afterFailures: 5000), 60)
    }

    await asyncTest("BeadsEventsWatcher: a failing bd is Manual until a retry works") {
        let run = try WatcherRun(output: [0: [event(1)]])
        try run.setFailing(true)
        run.start()
        await waitUntil("the first retry") { run.tails.count == 2 }
        check(run.watcher.isLive, false)   // launched again, but not yet known to work
        try run.setFailing(false)
        await waitUntil("the event") { run.received == [1] }
        check(run.watcher.isLive, true)
        check(run.tails.count, 3)
        await run.stop()
    }
}

/// One `bd events tail` line, with the fields the watcher needs.
private func event(_ seq: Int) -> String {
    #"{"seq":\#(seq),"ts":"2026-11-02T00:00:00Z","op":"update","issue_id":"t-\#(seq)","actor":"Test","issue":null}"#
}

/// The line for a checkpoint older than the journal, as bd 1.4.0 prints it with --json.
private func truncated(head: Int) -> String {
    #"{"code":"events_journal_truncated","error":"events journal truncated","floor":400,"head":\#(head),"since":0}"#
}

/// A watcher on a temporary workspace, with a fake `bd` whose `events tail --since N --follow`
/// prints `output[N]` and then waits, as the real one does. Also like the real one, it exits
/// after a truncation, and gives that as a record only with --json.
@MainActor private final class WatcherRun {
    let watcher = BeadsEventsWatcher()
    private(set) var received: [Int] = []
    private(set) var resyncs = 0
    private let workspace = TestIsolation.directory.appendingPathComponent("workspace-\(UUID().uuidString)")

    /// `exec` makes the wait the process that the watcher stops. It ends by itself in case the
    /// test program crashes first.
    private static let fakeBD = """
    #!/bin/sh
    echo "$$ $*" >> calls
    if [ "$1 $2 $3 $5" = "events tail --since --follow" ]; then
        if [ -f failing ]; then /bin/sleep 0.3; exit 1; fi
        if [ -f "since-$4" ]; then
            if /usr/bin/grep -q events_journal_truncated "since-$4"; then
                if [ "$6" = "--json" ]; then /bin/cat "since-$4"; else echo "Error: events journal truncated" >&2; fi
                exit 1
            fi
            /bin/cat "since-$4"
        fi
        exec /bin/sleep 300
    fi
    """

    init(output: [Int: [String]]) throws {
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        for (since, lines) in output {
            try Data((lines.joined(separator: "\n") + "\n").utf8)
                .write(to: workspace.appendingPathComponent("since-\(since)"))
        }
        let bd = TestIsolation.bin.appendingPathComponent("bd")
        try Data(Self.fakeBD.utf8).write(to: bd)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bd.path)
    }

    /// While failing, each tail runs for a moment and then exits with an error.
    func setFailing(_ failing: Bool) throws {
        let marker = workspace.appendingPathComponent("failing")
        if failing { try Data().write(to: marker) } else { try FileManager.default.removeItem(at: marker) }
    }

    func start() {
        watcher.start(workingDirectory: workspace.path,
                      onEvent: { [weak self] in self?.received.append($0.seq) },
                      onResync: { [weak self] in self?.resyncs += 1 })
    }

    /// Stops the watcher, and waits until every process it started is gone.
    func stop() async {
        watcher.stop()
        let pids = calls.compactMap { $0.first.flatMap { Int32($0) } }
        check(pids.isEmpty, false)
        await waitUntil("the fake bd processes to end") { pids.allSatisfy { kill($0, 0) != 0 } }
    }

    /// The position saved for the workspace, under the key the app uses.
    var checkpoint: Int? {
        (UserDefaults.standard.dictionary(forKey: "eventsCheckpoints") as? [String: Int])?[workspace.path]
    }

    /// The `--since` of each tail started, in order.
    var tails: [String] { calls.filter { $0.dropFirst().starts(with: ["events", "tail"]) }.map { $0[4] } }

    /// The fake bd's calls so far: process id, then arguments.
    private var calls: [[String]] {
        let text = (try? String(contentsOf: workspace.appendingPathComponent("calls"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
    }
}
