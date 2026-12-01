import SwiftUI
import AppKit

struct ActiveWorkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store()
    @AppStorage(Theme.scaleKey) private var textScale = 1.25

    var body: some Scene {
        WindowGroup("Active Work") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 560, minHeight: 560)
                .preferredColorScheme(.light)
                .onAppear { AppDelegate.store = store; store.start() }
        }
        .defaultSize(width: 860, height: 900)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Reload") { store.reload() }.keyboardShortcut("r")
                Divider()
                Button("Bigger Text") { textScale = min(2.0, textScale + 0.1) }.keyboardShortcut("=")
                Button("Smaller Text") { textScale = max(0.8, textScale - 0.1) }.keyboardShortcut("-")
                Button("Default Text Size") { textScale = 1.25 }.keyboardShortcut("0")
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

/// `ActiveWork --check-deploy [repo]` checks the private deploy config without changing anything:
/// it finds the tools through the config's shellInit, lists the test targets, and prints the commands a deploy would run.
func runDeployCheck(repo: String?) async {
    guard let c = DeployConfig.load() else { print("No deploy config at \(DeployConfig.url.path), or it does not parse."); return }
    print("config: \(DeployConfig.url.path)")
    print("repo roots: \(c.repoRoots.joined(separator: ", ")) · base: \(c.base) · target pattern: \(c.targetPattern ?? "(none)")")
    let names = (c.checkTools ?? ["git"]).filter { Safe.name($0) }.joined(separator: " ")
    let tools = await Shell.run("for t in \(names); do printf '%s: ' \"$t\"; whence -w \"$t\" || echo MISSING; done", shellInit: c.init_)
    print(tools.out.trimmingCharacters(in: .whitespacesAndNewlines))
    guard let repo else { return }
    let p = await Preflight.run(repo: repo, config: c)
    print("repo: \(p.repoPath) · branch: \(p.branch) · dirty: \(p.dirty) · behind origin: \(p.behind) · last tag: \(p.lastTag ?? "none")")
    print("targets: " + p.targets.map { $0.name }.joined(separator: ", "))
    for problem in p.problems { print("problem: " + problem) }
    let target = c.defaultTargets?[repo] ?? p.targets.first?.name ?? "TARGET"
    if let last = p.lastTag.flatMap(SemVer.init), let steps = DeployPipeline.build(config: c, pre: p, bump: "minor", tag: last.bump("minor"), target: target) {
        print("dry run (minor, \(target)) — nothing runs:")
        for s in steps { print("  [\(s.name)]\(s.noCancel ? " (cannot be stopped)" : "")\n    " + s.command.replacingOccurrences(of: "\n", with: "\n    ")) }
    }
}

/// `ActiveWork --render-markdown <file>` prints the HTML page for a Markdown file, for tests.
if let i = CommandLine.arguments.firstIndex(of: "--render-markdown"), CommandLine.arguments.count > i + 1,
   let md = try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8) {
    print(Markdown.page(Loader.frontMatter(md).1))
    exit(0)
}

/// `ActiveWork --print-golive-guard <command>` prints the guard script, for tests.
if let i = CommandLine.arguments.firstIndex(of: "--print-golive-guard"), CommandLine.arguments.count > i + 1 {
    print(GoLiveGuard.script(command: CommandLine.arguments[i + 1]))
    exit(0)
}

/// `ActiveWork --check-claude` checks that the app can find the claude command and the shell environment.
if CommandLine.arguments.contains("--check-claude") {
    let sem = DispatchSemaphore(value: 0)
    Task {
        if let e = await ClaudeEnv.resolve() {
            print("claude: \(e.path)")
            print("PATH has \((e.env["PATH"] ?? "").split(separator: ":").count) folders; HOME=\(e.env["HOME"] ?? "?")")
        } else { print("claude: NOT FOUND") }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--check-deploy") {
    let repo = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : nil
    let sem = DispatchSemaphore(value: 0)
    Task { await runDeployCheck(repo: repo); sem.signal() }
    sem.wait()
    exit(0)
}

if CommandLine.arguments.contains("--check") {
    runCheck()
    exit(0)
}
NSApplication.shared.setActivationPolicy(.regular)
ActiveWorkApp.main()
