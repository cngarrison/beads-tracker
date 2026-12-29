// TestRunner.swift
// Entry point of the test program, its helpers, and what keeps it away from the real bd, network
// and settings. `make test` compiles the app's sources with
// tests/*.swift into BeadsTrackerTests and runs it; nothing here goes into the app.

import Foundation
import ObjectiveC

@main
struct TestRunner {
    @MainActor static func main() async {
        setvbuf(stdout, nil, _IONBF, 0)   // so a test that crashes has already been named
        do { try await TestIsolation.begin() } catch {
            TestIsolation.end()
            print("❌  No tests were run: \(error)")
            exit(1)
        }
        modelsTests()
        beadsRunnerTests()
        await workspaceStoreTests()
        reviewToolsTests()
        issueListViewTests()
        await freeformCreateTests()
        await freeformUpdateTests()
        await quickChatTests()
        await beadsEventsWatcherTests()
        TestIsolation.end()

        print("")
        guard failedTests.isEmpty else {
            print("❌  \(failedTests.count) of \(testCount) tests failed:")
            for name in failedTests { print("    \(name)") }
            exit(1)
        }
        print("✅  \(testCount) tests passed")
    }
}

// MARK: - Helpers

@MainActor private var testCount = 0
@MainActor private var failedTests: [String] = []
@MainActor private var currentFailures: [String] = []

/// Runs one named test. It fails if any `check` in it fails or it throws; the rest still run.
@MainActor func test(_ name: String, _ body: () throws -> Void) {
    beginTest(name)
    do { try body() } catch { currentFailures.append("threw \(error)") }
    endTest(name)
}

/// `test` for code that has to be awaited.
@MainActor func asyncTest(_ name: String, _ body: @MainActor () async throws -> Void) async {
    beginTest(name)
    do { try await body() } catch { currentFailures.append("threw \(error)") }
    endTest(name)
}

@MainActor private func beginTest(_ name: String) {
    testCount += 1
    currentFailures = []
    print("\(name) … ", terminator: "")
}

@MainActor private func endTest(_ name: String) {
    print(currentFailures.isEmpty ? "ok" : "FAILED")
    for failure in currentFailures { print("    \(failure)") }
    if !currentFailures.isEmpty { failedTests.append(name) }
}

/// Fails the current test unless the two values are equal.
@MainActor func check<T: Equatable>(_ actual: T, _ expected: T, file: String = #fileID, line: Int = #line) {
    guard actual != expected else { return }
    currentFailures.append("\(file):\(line): expected \(expected), got \(actual)")
}

/// Waits until `condition` holds, and fails the current test if it still doesn't after a time
/// long enough for a busy machine. Use this rather than sleeping for a fixed time.
@MainActor func waitUntil(_ what: String, file: String = #fileID, line: Int = #line,
                          _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(60)
    while !condition() {
        guard Date() < deadline else {
            currentFailures.append("\(file):\(line): timed out waiting for \(what)")
            return
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}

struct TestError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

// MARK: - Isolation

/// Keeps the tests away from the real `bd`, the network, and the app's settings and logs. All of
/// it is replaced from here, so the app's code needs no hooks for it, and `begin` checks each
/// part, so that nothing runs if one of them stops working. The Keychain is not replaced: tests
/// must not call `AnthropicKeychain`.
@MainActor enum TestIsolation {
    /// Temporary, removed by `end`. Also stands in for the home folder: the app's log and saved
    /// Claude requests go there (saving one deletes old ones, which would be the user's).
    static let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory())
        .appendingPathComponent("BeadsTrackerTests-\(UUID().uuidString)", isDirectory: true)
        .resolvingSymlinksInPath()
    /// The only folder commands are looked up in. A test that needs a `bd` puts a fake one here.
    static let bin = directory.appendingPathComponent("bin", isDirectory: true)

    static func begin() async throws {
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)

        setenv("CFFIXED_USER_HOME", directory.path, 1)
        guard BriefRecorder.directory.path.hasPrefix(directory.path + "/") else {
            throw TestError("the home folder was not replaced")
        }

        // The test program is built beside Info.plist, which gives it the app's bundle id, so
        // the real UserDefaults.standard is the app's own settings.
        let defaults = MemoryDefaults()
        let standard: @convention(block) (AnyObject) -> UserDefaults = { _ in defaults }
        try replace(UserDefaults.self, class: true, "standardUserDefaults") { _ in standard }
        guard UserDefaults.standard === defaults else { throw TestError("UserDefaults was not replaced") }

        // Setting PATH isn't enough: BeadsRunner.pathHelperEnvironment puts the folders in
        // /etc/paths first, and the real bd may be in one. So replace it as a process gets it.
        setenv("PATH", bin.path, 1)
        let path = bin.path
        let selector = NSSelectorFromString("setEnvironment:")
        try replace(object_getClass(Process()), class: false, "setEnvironment:") { original in
            typealias Setter = @convention(c) (AnyObject, Selector, NSDictionary?) -> Void
            let set = unsafeBitCast(original, to: Setter.self)
            let block: @convention(block) (AnyObject, NSDictionary?) -> Void = { process, environment in
                var environment = environment as? [String: String] ?? [:]
                environment["PATH"] = path
                set(process, selector, environment as NSDictionary)
            }
            return block
        }
        let process = Process()
        process.environment = BeadsRunner.pathHelperEnvironment()
        guard process.environment?["PATH"] == path else { throw TestError("the PATH of processes was not replaced") }

        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)   // the default is the app's, on disk
        guard URLCache.shared.diskCapacity == 0 else { throw TestError("the URL cache was not replaced") }
        // ".invalid" never resolves, so this can't reach a server even if the stub is not used.
        URLProtocol.registerClass(NetworkStub.self)
        NetworkStub.respond = { _ in Data("stub".utf8) }
        defer { NetworkStub.respond = nil }
        let answer = try? await URLSession.shared.data(from: URL(string: "https://stub.invalid/")!).0
        guard answer == Data("stub".utf8) else { throw TestError("network requests were not replaced") }
    }

    static func end() {
        TailProcessRegistry.shared.terminateAll()
        try? FileManager.default.removeItem(at: directory)
    }

    /// Replaces an Objective-C method for the rest of the run. `make` gets the original.
    private static func replace(_ type: AnyClass?, class isClassMethod: Bool, _ name: String,
                                with make: (IMP) -> Any) throws {
        let selector = NSSelectorFromString(name)
        guard let method = isClassMethod ? class_getClassMethod(type, selector) : class_getInstanceMethod(type, selector)
        else { throw TestError("no method \(name)") }
        method_setImplementation(method, imp_implementationWithBlock(make(method_getImplementation(method))))
    }
}

/// Settings held in memory.
private final class MemoryDefaults: UserDefaults {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    override func dictionary(forKey key: String) -> [String: Any]? { object(forKey: key) as? [String: Any] }
    override func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    override func removeObject(forKey key: String) { set(nil, forKey: key) }
}

/// Answers every URLSession.shared request with what `respond` returns for its body, and fails
/// it when `respond` is nil. No request reaches the network.
final class NetworkStub: URLProtocol {
    /// Set before the request is made, from the test making it; called on URLSession's thread.
    nonisolated(unsafe) static var respond: ((Data) -> Data)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let respond = Self.respond, let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: respond(body()))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// URLSession hands a request's body over as a stream.
    private func body() -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(contentsOf: buffer[..<count])
        }
        return data
    }
}
