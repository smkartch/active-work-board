import SwiftUI
import AppKit

struct ActiveWorkApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup("Active Work") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 560, minHeight: 560)
                .preferredColorScheme(.light)
                .onAppear { store.start() }
        }
        .defaultSize(width: 860, height: 900)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Reload") { store.reload() }.keyboardShortcut("r")
            }
        }
    }
}

/// `ActiveWork --check` prints what the board would show, then exits. It opens no window.
func runCheck() {
    let s = Loader().load()
    let needs = Board.needs(s)
    print("needs you: \(needs.count)")
    for n in needs { print("  - \(n.name): \(n.what)\(n.refineTaskId != nil ? " [refine]" : "")") }
    print("agents running: \(Board.running(s).count)")
    for lane in Board.lanes {
        let rows = s.work.filter { ($0.lane ?? "active") == lane.key }
        print("lane \(lane.key): \(rows.count)\(rows.isEmpty ? "" : " — " + rows.map { $0.taskId }.joined(separator: ", "))")
    }
    print("queue: \(s.queue.count) — " + s.queue.map { "\($0.taskId)=\($0.status)" }.joined(separator: ", "))
    print("items: \(s.items.count) — " + s.items.map { "\($0.id)=\($0.state)/\($0.item.shipStatus ?? "-")" }.joined(separator: ", "))
    if !s.problems.isEmpty { print("problems: " + s.problems.joined(separator: "; ")) }
    print("refine folder: \(Loader.repoFolder)")
    if let id = needs.compactMap({ $0.refineTaskId }).first, let u = Board.refineURL(taskId: id) { print("refine url: \(u.absoluteString)") }
}

if CommandLine.arguments.contains("--check") {
    runCheck()
    exit(0)
}
NSApplication.shared.setActivationPolicy(.regular)
ActiveWorkApp.main()
