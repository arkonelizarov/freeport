import FreeportCore
import Foundation

/// One delivery, as the window shows it.
struct Transfer: Identifiable {
    enum State: Equatable { case connecting, waiting, moving, done, failed(String) }

    let id: UUID
    let peerID: String
    var peerName: String
    let isIncoming: Bool
    var title = ""
    var total: Int64 = 0
    var moved: Int64 = 0
    var state = State.connecting
    /// Links that were not sent.
    var leftOut = 0
    var received: [URL] = []

    var isActive: Bool { [.connecting, .waiting, .moving].contains(state) }
}

/// One Mac in the list.
struct Row: Identifiable, Equatable {
    let id: String
    let name: String
    let caption: String
    /// What has become of the files, for VoiceOver.
    var news: String?
    var isActive = false
    /// How much has moved, from 0 to 1.
    var progress: Double?
    var isDone = false
    var received: [URL] = []

    init(id: String, name: String, caption: String) {
        self.id = id
        self.name = name
        self.caption = caption
    }

    init(id: String, name: String, isPaired: Bool, transfers: [Transfer]) {
        self.id = id
        self.name = name
        let active = transfers.filter(\.isActive)
        isActive = !active.isEmpty
        guard let last = active.last ?? transfers.last else {
            caption = isPaired ? "Drop files here" : "Drop files here to pair"
            return
        }
        switch last.state {
        case .connecting: caption = "Connecting…"
        case .waiting: caption = "Click Show PIN on that Mac"
        case .moving:
            // Several at once count as one.
            let portion = portion(of: active.map { ($0.moved, $0.total) })
            progress = portion
            let what = "\(last.isIncoming ? "Receiving" : "Sending") \(last.title)"
            caption = "\(what) · \(Int(portion * 100))%"
            news = what
        case .done:
            caption = "\(last.isIncoming ? "Received" : "Sent") \(last.title)"
                + (last.leftOut > 0 ? " without \(last.leftOut) link\(last.leftOut == 1 ? "" : "s")" : "")
            isDone = true
            received = last.received
        case .failed(let reason): caption = reason
        }
        news = news ?? caption
    }
}
