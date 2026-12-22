import Foundation

enum Update {
    /// Installs once Freeport is not in use, or not at all if auto-update is turned off meanwhile.
    @MainActor
    static func whenUnused(isEnabled: @MainActor () -> Bool, canRestart: @MainActor () -> Bool, pause: Duration = .seconds(1),
                                  check: @MainActor () async throws -> Void, install: @MainActor () throws -> Void) async throws {
        while isEnabled() {
            if canRestart() {
                // Once more, because the wait may have been long: what is installed must be what was checked.
                try await check()
                // That took a moment too: files may be moving now, or auto-update may be off.
                if isEnabled(), canRestart() { return try install() }
            }
            try await Task.sleep(for: pause)
        }
    }
}
