// A stand-in for AppModel with example Macs, so the real window can be drawn without starting the app.
import AppKit
import FreeportCore

struct PairRequest: Equatable { let name: String }
struct PINShown: Equatable { let transfer = UUID(); let name: String; let pin: String }
struct PINAsked: Equatable { let id = UUID(); let name: String; let isRetry: Bool }

@MainActor final class AppModel: ObservableObject {
    nonisolated(unsafe) static var folder = URL.homeDirectory.appending(path: "Freeport")
    var rows: [Row]
    var pairRequest: PairRequest?
    var pinShown: PINShown?
    var pinAsked: PINAsked?
    var waiting: [URL] = []
    var message: String?
    var isNetworkDenied = false
    var problem: String?
    var isHolding = false
    var paired: [Device] = []
    var isWindowOpen = false
    var isRecording = false
    var shortcut: Shortcut? = .standard
    func close() {}
    var updateNote: String?
    @Published var autoLaunch = true
    @Published var autoUpdate = true
    @Published var claudeAccess = false
    var offersClaudeHelp = false
    func openClaudeHelp() {}
    func clearHistory() {}

    init(_ rows: [Row], pinShown: PINShown? = nil, pinAsked: PINAsked? = nil, pairRequest: PairRequest? = nil,
         isNetworkDenied: Bool = false, message: String? = nil) {
        self.rows = rows
        self.pinShown = pinShown
        self.pinAsked = pinAsked
        self.pairRequest = pairRequest
        self.isNetworkDenied = isNetworkDenied
        self.message = message
    }

    func answer(_ request: PairRequest, allow: Bool) {}
    func enter(_ pin: String?) {}
    func openFolder() {}
    func changeFolder() {}
    func choose(_ row: Row) {}
    func cancel(_ row: Row) {}
    func reveal(_ urls: [URL]) {}
    func send(_ urls: [URL], to id: String) {}
    func isPaired(_ row: Row) -> Bool { true }
    func unpair(_ id: String) {}
}
