import Foundation
import SwiftUI

@MainActor
final class Store: ObservableObject {
    @Published var snapshot = Snapshot()
    @Published var lastLoad: Date?
    @Published var flash: [String: String] = [:]
    let loader = Loader()
    private var timer: Timer?

    func start() {
        guard timer == nil else { return }
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }

    func reload() {
        snapshot = loader.load()
        lastLoad = Date()
    }

    func decide(_ row: ItemRow, _ decision: String, note: String) {
        do {
            try loader.writeDecision(itemId: row.id, decision: decision, note: note)
            flash[row.id] = decision == "new" ? "Moved back to review." : "Saved."
            reload()
        } catch {
            flash[row.id] = "The decision did not save: \(error.localizedDescription)"
        }
    }

    func runNow(_ taskId: String) {
        if let url = Board.runURL(taskId: taskId) { NSWorkspace.shared.open(url) }
    }

    func openRefine(_ taskId: String) {
        if let url = Board.refineURL(taskId: taskId) { NSWorkspace.shared.open(url) }
    }

    func open(_ s: String?) {
        guard let s, s.hasPrefix("https://"), let url = URL(string: s) else { return }
        NSWorkspace.shared.open(url)
    }

    func openFile(_ url: URL) { NSWorkspace.shared.open(url) }
    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}
