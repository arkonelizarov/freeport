import Foundation
import Testing
@testable import FreeportCore

/// A step of a test that did not come in time.
struct Overdue: Error, CustomStringConvertible {
    let step: String
    var description: String { "Waited too long for \(step)." }
}

/// Every wait in the tests ends, and says what it was waiting for.
func waiting<T: Sendable>(for step: String, seconds: Double = 20, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask(operation: body)
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw Overdue(step: step)
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}

/// `waitUntilExit` now and then never comes back in an async test.
func end(of process: Process, _ name: String, seconds: Double = 60) throws {
    let start = ContinuousClock.now
    while process.isRunning {
        guard .now - start < .seconds(seconds) else {
            process.terminate()
            throw Overdue(step: "the end of \(name)")
        }
        usleep(2000)
    }
}

extension SecureChannel {
    /// `receive` with a limit.
    func next(_ kind: Kind) async throws -> Data { try await waiting(for: "a message of the kind \(kind)") { try await self.receive(kind) } }
    func reply() async throws -> Reply { try decode(Reply.self, await next(.reply)) }
}

/// Runs a program of macOS and waits for its end, but not forever.
func run(_ tool: String, _ arguments: String..., in folder: URL? = nil) throws {
    let process = Process()
    process.executableURL = URL(filePath: tool)
    process.arguments = arguments
    process.currentDirectoryURL = folder
    process.standardError = FileHandle.nullDevice
    try process.run()
    try end(of: process, tool)
    #expect(process.terminationStatus == 0, "\(tool)")
}
