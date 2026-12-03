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
        jobs = DeployJob.loadSaved()
        goLiveJobs = DeployJob.loadSaved(kind: "golive")
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        refreshMerged()
        refreshLocalWork()
        mergeTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshMerged(); self?.refreshLocalWork() }
        }
        pendingTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.firePending() }
        }
        // For tests: ACTIVE_WORK_SNAPSHOT=<file.png> saves an image of the window every 2 seconds.
        // The app draws its own window, so this needs no screen recording permission.
        if let path = ProcessInfo.processInfo.environment["ACTIVE_WORK_SNAPSHOT"], !path.isEmpty {
            Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
                Task { @MainActor in
                    guard let v = NSApp.windows.first(where: { $0.isVisible })?.contentView,
                          let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
            }
        }
    }

    private var mergeTimer: Timer?
    /// Result IDs whose branch is merged into the base branch on origin. Filled by refreshMerged().
    @Published var merged: Set<String> = []
    /// Result ID → its worktree's local state, for results whose work may exist only on this Mac. Filled by refreshLocalWork().
    @Published var localWork: [String: LocalWork] = [:]
    /// Actions the user took that wait out the Undo time before they are written. See Actions.swift.
    @Published var pending: [PendingAction] = []
    var pendingKeys: Set<String> { Set(pending.map { $0.cardKey }) }
    var pendingTimer: Timer?
    /// True in the self-test: startAgent records the run and its prompt, and starts nothing.
    var dryRunAgents = false

    func reload() {
        snapshot = loader.load()
        deployConfig = DeployConfig.load()
        lastLoad = Date()
    }

    // MARK: Deploys

    /// Nil when ~/.claude/overnight/deploy.json is missing or does not parse. Then the app shows no Deploy button.
    @Published var deployConfig: DeployConfig?
    /// The latest deploy job for each repo.
    @Published var jobs: [String: DeployJob] = [:]
    /// The latest go-live request for each repo.
    @Published var goLiveJobs: [String: DeployJob] = [:]
    /// The job that the deploy sheet shows, after it ends.
    @Published var shownJob: String?

    func latestJob(repo: String) -> DeployJob? { jobs[repo] }
    func isDeploying(repo: String) -> Bool { jobs[repo]?.state == .running }
    var runningDeploys: Int { jobs.values.filter { $0.state == .running }.count }
    /// Background Claude runs (Run now, refine chats). Filled in by Agents.swift.
    var runningAgents: Int { agentRuns.values.filter { $0.isRunning }.count }
    @Published var agentRuns: [String: AgentRun] = [:]

    func startDeploy(_ job: DeployJob, pre: Preflight, config: DeployConfig) {
        guard !isDeploying(repo: job.repo) else { return }   // one deploy for each repo at a time
        jobs[job.repo] = job
        shownJob = job.id
        DeployPipeline.run(job, pre: pre, config: config) { [weak self] in
            self?.objectWillChange.send()
            self?.refreshMerged()
            if job.state == .succeeded { Notify.post("Deployed \(job.tag) to \(job.target)", job.repo) }
            else { Notify.post("Deploy \(job.state == .cancelled ? "stopped" : "failed"): \(job.repo)", "Open Active Work to see the log.") }
        }
    }

    // MARK: What the user is looking at

    /// The item the user last opened: a result, a brief, a task, a deploy. The side panel's agent reads it.
    struct Focus: Codable, Equatable {
        var kind: String
        var id: String
        var title: String
        var repo: String? = nil
        var branch: String? = nil
        var taskId: String? = nil
    }
    @Published var focus: Focus?
    var tab = "Now" { didSet { if tab != oldValue { writeAppState() } } }

    func setFocus(_ f: Focus) {
        guard f != focus else { return }
        focus = f
        writeAppState()
    }

    /// One line that goes before each side-panel message, so the agent knows what "this" means.
    func contextLine() -> String {
        var s = "[Active Work: tab \(tab)"
        if let f = focus {
            s += " · focus: \(f.kind) \(f.id) \"\(f.title)\""
            if let r = f.repo { s += " repo \(r)" }
            if let b = f.branch { s += " branch \(b)" }
            // The stage that the card shows: it already counts merges, deploys and go-live requests.
            if f.kind == "result" || f.kind == "golive", let row = snapshot.items.first(where: { $0.id == f.id }), let st = stage(row) { s += " · stage \(st.label)" }
            else if let t = f.taskId, let st = stage(taskId: t) { s += " · stage \(st.label)" }
        }
        return s + "]"
    }

    /// Writes board/app-state.json. Only the app writes it; the side panel's agent reads it.
    func writeAppState() {
        let dir = loader.boardDir
        struct State: Codable { var tab: String; var focus: Focus?; var updatedAt: String }
        let state = State(tab: tab, focus: focus, updatedAt: ISO8601DateFormatter().string(from: Date()))
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? enc.encode(state).write(to: dir.appendingPathComponent("app-state.json"), options: .atomic)
    }

    // MARK: Agents in the background

    func agentRun(_ kind: AgentRun.Kind, _ taskId: String) -> AgentRun? { agentRuns["\(kind.rawValue)-\(taskId)"] }

    /// Starts Claude in the background, in the refine folder. A run that is still going is reused.
    @discardableResult
    func startAgent(_ kind: AgentRun.Kind, taskId: String, title: String, prompt: String, extraArgs: [String] = []) -> AgentRun {
        if let r = agentRun(kind, taskId), r.isRunning { return r }
        let r = AgentRun(taskId: taskId, kind: kind, title: title)
        r.extraArgs = extraArgs
        agentRuns[r.id] = r
        // Tests record the run but never start Claude.
        if dryRunAgents { r.lines.append(AgentLine(kind: .you, text: prompt)); return r }
        r.start(prompt: prompt, cwd: Loader.repoFolder) { [weak self] run in
            self?.objectWillChange.send()
            self?.reload()
            if run.kind == .run { Notify.post(run.exitCode == 0 ? "Agent finished" : "Agent stopped", run.title) }
        }
        return r
    }

    /// The side panel's chat. "New chat" ends the old one first.
    func newPanelChat() {
        agentRun(.chat, "panel")?.stop()
        let r = AgentRun(taskId: "panel", kind: .chat, title: "Claude")
        // The active-work agent knows the app and the flow's files. --add-dir lets it read them from the refine folder.
        r.extraArgs = ["--agent", "active-work", "--add-dir", NSHomeDirectory() + "/.claude/overnight"]
        r.contextLine = { [weak self] in self?.contextLine() ?? "" }
        agentRuns[r.id] = r
        writeAppState()
        r.start(prompt: "", cwd: Loader.repoFolder) { [weak self] _ in self?.objectWillChange.send() }
    }

    /// Run now: the executor runs one ready task in the background.
    @discardableResult
    func runNow(_ taskId: String, title: String) -> AgentRun {
        startAgent(.run, taskId: taskId, title: title, prompt: "Run the executor for task \(Board.safeId(taskId)) now.")
    }

    /// Run daily: the daily skill writes today's edition to board/daily/, and the Daily tab shows it.
    @discardableResult
    func runDaily() -> AgentRun {
        startAgent(.run, taskId: "daily", title: "Daily rundown", prompt: Daily.prompt(),
                   extraArgs: ["--add-dir", NSHomeDirectory() + "/.claude/overnight"])
    }

    /// Refine: a chat with the refiner, inside the app.
    @discardableResult
    func refine(_ taskId: String, title: String) -> AgentRun {
        startAgent(.chat, taskId: taskId, title: title, prompt: "Refine task \(Board.safeId(taskId)) for the agent flow.")
    }

    /// Opens the same request in a new Claude Code session, when the user prefers the Claude app.
    func openRefineInClaude(_ taskId: String) {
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

/// Shows a macOS notification. Uses osascript, so the unsigned app needs no notification setup.
enum Notify {
    static func post(_ title: String, _ body: String) {
        let esc = { (s: String) in s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "display notification \"\(esc(body))\" with title \"\(esc(title))\""]
        try? p.run()
    }
}

/// Asks before the app quits while a deploy runs, because a release that stops halfway can leave no release branch.
final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static weak var store: Store?

    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A decision that waits out its Undo time is the user's click: write it now, before the app quits.
        AppDelegate.store?.flushPending()
        guard let store = AppDelegate.store, store.runningDeploys > 0 || store.runningAgents > 0 else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "Work is still running"
        a.informativeText = "A deploy or an agent is still running. If you quit now, it stops. A release that stops halfway can leave no release branch."
        a.addButton(withTitle: "Keep running")
        a.addButton(withTitle: "Quit anyway")
        return a.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }
}
