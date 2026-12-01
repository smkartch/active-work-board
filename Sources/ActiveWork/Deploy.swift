import Foundation
import SwiftUI

// MARK: Config

/// The deploy pipeline. It lives in a private file, ~/.claude/overnight/deploy.json, never in this repo.
/// See deploy.example.json. Without the file, the app shows no Deploy button.
struct DeployConfig: Codable {
    struct Step: Codable, Hashable {
        var name: String
        var run: String
        /// True for a step that must never be stopped halfway, such as a release that deletes and pushes a branch.
        var noCancel: Bool?
    }
    struct Targets: Codable {
        /// A command that prints JSON. Placeholders: {repo}, {repoPath}. Its exit code is ignored when stdout parses.
        var command: String
        /// The key that holds a map of target name → list of deployments.
        var jsonKey: String?
    }

    /// Shell lines that run before every command, for PATH, credentials and shell functions.
    var shellInit: String?
    /// Folders that hold the repos.
    var repoRoots: [String]
    var baseBranch: String?
    /// Only targets whose name matches this regular expression can be picked. Use it to keep the button on test targets.
    var targetPattern: String?
    /// repo name → target to preselect.
    var defaultTargets: [String: String]?
    var targets: Targets?
    /// Used when there is no targets command.
    var staticTargets: [String]?
    /// The number to send to the tag command's menu for each bump: major, minor, patch.
    var versionMenu: [String: Int]?
    /// Creates the tag at HEAD. Placeholders: {menu}, {tag}, {lastTag} (the release tag that the sheet bumps).
    var tagCommand: String
    /// Pushes the tag. Default: git push origin {tag}
    var pushTagCommand: String?
    var beforeTag: [Step]?
    var afterTag: [Step]
    /// Commands that `--check-deploy` looks for through shellInit. Default: git.
    var checkTools: [String]?
    /// The Go live request. Without it, the app shows no Go live button. See GoLive.swift.
    var goLive: GoLiveConfig?

    static var url: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/overnight/deploy.json") }

    static func load() -> DeployConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DeployConfig.self, from: data)
    }

    var base: String { baseBranch ?? "main" }
    var init_: String { shellInit ?? "" }

    func repoPath(_ repo: String) -> String? {
        for root in repoRoots {
            let p = (root as NSString).expandingTildeInPath + "/" + repo
            if FileManager.default.fileExists(atPath: p + "/.git") { return p }
        }
        return nil
    }

    func knownRepos() -> [String] {
        var out = Set<String>()
        for root in repoRoots {
            let r = (root as NSString).expandingTildeInPath
            for name in (try? FileManager.default.contentsOfDirectory(atPath: r)) ?? [] where FileManager.default.fileExists(atPath: r + "/" + name + "/.git") {
                out.insert(name)
            }
        }
        return out.sorted()
    }
}

// MARK: Checks on the values that go into commands

enum Safe {
    static func name(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) != nil }
    static func tag(_ s: String) -> Bool { s.range(of: #"^[A-Za-z]*\d+\.\d+\.\d+$"#, options: .regularExpression) != nil }
    static func fill(_ template: String, _ values: [String: String]) -> String {
        var s = template
        for (k, v) in values { s = s.replacingOccurrences(of: "{\(k)}", with: v) }
        return s
    }
}

struct SemVer {
    let prefix: String, major: Int, minor: Int, patch: Int
    init?(_ s: String) {
        guard let m = s.range(of: #"^([A-Za-z]*)(\d+)\.(\d+)\.(\d+)$"#, options: .regularExpression), m.lowerBound == s.startIndex else { return nil }
        let pre = s.prefix { $0.isLetter }
        let nums = s.dropFirst(pre.count).split(separator: ".").compactMap { Int($0) }
        guard nums.count == 3 else { return nil }
        prefix = String(pre); major = nums[0]; minor = nums[1]; patch = nums[2]
    }
    func bump(_ kind: String) -> String {
        switch kind {
        case "major": return "\(prefix)\(major + 1).0.0"
        case "minor": return "\(prefix)\(major).\(minor + 1).0"
        default: return "\(prefix)\(major).\(minor).\(patch + 1)"
        }
    }
}

// MARK: Preflight

struct Preflight {
    var repo = ""
    var repoPath = ""
    var branch = ""
    var dirty = false
    var behind = 0
    var aheadOfOrigin = 0
    var lastTag: String?
    var targets: [(name: String, deployments: [String])] = []
    var problems: [String] = []
    var ready: Bool { problems.isEmpty && lastTag != nil }

    static func run(repo: String, config c: DeployConfig) async -> Preflight {
        var p = Preflight(repo: repo)
        guard Safe.name(repo) else { p.problems.append("The repo name has characters that are not allowed."); return p }
        guard let path = c.repoPath(repo) else { p.problems.append("Could not find \(repo) in the repo folders of the deploy config."); return p }
        p.repoPath = path
        let base = c.base
        let fetch = await Shell.run("git fetch -q origin --tags", cwd: path, shellInit: c.init_)
        if fetch.code != 0 { p.problems.append("git fetch failed: " + fetch.err.trimmingCharacters(in: .whitespacesAndNewlines)) }
        p.branch = await Shell.run("git rev-parse --abbrev-ref HEAD", cwd: path).out.trimmingCharacters(in: .whitespacesAndNewlines)
        p.dirty = !(await Shell.run("git status --porcelain", cwd: path).out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if p.dirty { p.problems.append("The checkout has uncommitted changes. Commit or stash them, then check again.") }
        p.behind = Int(await Shell.run("git rev-list --count \(base)..origin/\(base)", cwd: path).out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        p.aheadOfOrigin = Int(await Shell.run("git rev-list --count origin/\(base)..\(base)", cwd: path).out.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        if p.aheadOfOrigin > 0 { p.problems.append("Local \(base) has \(p.aheadOfOrigin) commit(s) that are not on origin. Push or reset them first.") }
        let tag = await Shell.run("git describe --tags --abbrev=0 --exclude '*-*' origin/\(base)", cwd: path).out.trimmingCharacters(in: .whitespacesAndNewlines)
        if SemVer(tag) != nil { p.lastTag = tag } else { p.problems.append("Could not find a release tag (like 1.2.3) on origin/\(base).") }
        p.targets = await loadTargets(repo: repo, path: path, config: c)
        if p.targets.isEmpty { p.problems.append("No test target is listed for \(repo). The app does not guess one.") }
        return p
    }

    static func loadTargets(repo: String, path: String, config c: DeployConfig) async -> [(String, [String])] {
        var all: [(String, [String])] = []
        if let t = c.targets {
            let r = await Shell.run(Safe.fill(t.command, ["repo": repo, "repoPath": path]), cwd: path, shellInit: c.init_)
            if let start = r.out.firstIndex(of: "{"),
               let obj = try? JSONSerialization.jsonObject(with: Data(r.out[start...].utf8)) as? [String: Any] {
                let map = (t.jsonKey.flatMap { obj[$0] } as? [String: Any]) ?? obj
                for (k, v) in map { all.append((k, (v as? [String]) ?? [])) }
            }
        }
        for s in c.staticTargets ?? [] where !all.contains(where: { $0.0 == s }) { all.append((s, [])) }
        let pattern = c.targetPattern ?? ".*"
        return all.filter { Safe.name($0.0) && $0.0.range(of: pattern, options: .regularExpression) != nil }.sorted { $0.0 < $1.0 }
    }
}

// MARK: The job

final class DeployJob: ObservableObject, Identifiable {
    enum State: String, Codable { case running, succeeded, failed, cancelled }
    enum StepState: String, Codable { case pending, running, done, failed, skipped }
    struct JobStep: Identifiable, Codable {
        let id: Int
        let name: String
        let command: String
        let noCancel: Bool
        var state: StepState = .pending
    }
    struct Saved: Codable {
        var id, repo, tag, target, startedAt: String
        var taskId: String?
        /// "deploy" or "golive". Older files have none, so they are deploys.
        var kind: String?
        var state: State
        var steps: [JobStep]
        var log: [String]
    }

    let id: String
    let repo: String
    let tag: String
    let target: String
    let startedAt: Date
    /// The ClickUp task this deploy belongs to, when it started from a task or a result.
    let taskId: String?
    /// "deploy" (tag and release to a test target) or "golive" (a request to ops for a live deployment).
    let kind: String
    @Published var steps: [JobStep]
    @Published var log: [String] = []
    @Published var state: State = .running
    private var current: StreamingProcess?
    private var cancelled = false

    /// A finished deploy, loaded from board/deploys/ after the app starts again.
    init(saved s: Saved) {
        id = s.id; repo = s.repo; tag = s.tag; target = s.target; taskId = s.taskId; kind = s.kind ?? "deploy"
        startedAt = ISO8601DateFormatter().date(from: s.startedAt) ?? Date()
        steps = s.steps; log = s.log
        // A deploy that was running when the app quit did not finish.
        state = s.state == .running ? .failed : s.state
        if s.state == .running { log.append("The app quit while this deploy ran. Check the repo and the release branch by hand.") }
    }

    static func loadSaved(kind: String = "deploy") -> [String: DeployJob] {
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/overnight/board/deploys")
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        var latest: [String: DeployJob] = [:]
        for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if let d = try? Data(contentsOf: f), let s = try? JSONDecoder().decode(Saved.self, from: d), (s.kind ?? "deploy") == kind { latest[s.repo] = DeployJob(saved: s) }
        }
        return latest
    }

    init(repo: String, tag: String, target: String, taskId: String?, kind: String = "deploy", steps: [JobStep]) {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        self.id = "\(f.string(from: Date()))-\(kind == "deploy" ? "" : kind + "-")\(repo)"
        self.repo = repo; self.tag = tag; self.target = target; self.taskId = taskId; self.kind = kind; self.steps = steps; self.startedAt = Date()
    }

    var currentStep: JobStep? { steps.first { $0.state == .running } }
    var canCancel: Bool { state == .running && !(currentStep?.noCancel ?? false) }

    func cancel() {
        guard canCancel else { return }
        cancelled = true
        current?.terminate()
    }

    func append(_ line: String) {
        log.append(line)
        if log.count > 600 { log.removeFirst(log.count - 600) }
    }

    /// Runs one command and streams its output. Returns the exit code.
    @MainActor func runStep(_ index: Int, cwd: String, shellInit: String) async -> Int32 {
        steps[index].state = .running
        append("$ " + steps[index].command)
        save()
        let p = StreamingProcess(executable: "/bin/zsh", arguments: ["-l", "-c", shellInit.isEmpty ? steps[index].command : "\(shellInit)\n\(steps[index].command)"], cwd: cwd)
        current = p
        let code: Int32 = await withCheckedContinuation { cont in
            p.onLine = { [weak self] l in self?.append(l) }
            p.onExit = { c in cont.resume(returning: c) }
            do { try p.start() } catch { self.append("Could not start: \(error.localizedDescription)"); cont.resume(returning: -1) }
        }
        current = nil
        steps[index].state = code == 0 ? .done : .failed
        save()
        return code
    }

    var wasCancelled: Bool { cancelled }

    func save() {
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/overnight/board/deploys")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let s = Saved(id: id, repo: repo, tag: tag, target: target, startedAt: ISO8601DateFormatter().string(from: startedAt), taskId: taskId, kind: kind, state: state, steps: steps, log: Array(log.suffix(200)))
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted]
        try? enc.encode(s).write(to: dir.appendingPathComponent("\(id).json"), options: .atomic)
    }
}

/// Builds and runs the pipeline. The order is fixed: update the base branch, the steps before the tag,
/// create and check the tag, push only that tag, the steps after the tag, then switch back.
enum DeployPipeline {
    static func build(config c: DeployConfig, pre: Preflight, bump: String, tag: String, target: String) -> [DeployJob.JobStep]? {
        guard Safe.tag(tag), Safe.name(target), Safe.name(pre.repo), let menu = c.versionMenu?[bump] else { return nil }
        guard let last = pre.lastTag, Safe.tag(last) else { return nil }
        let vals = ["repo": pre.repo, "repoPath": pre.repoPath, "base": c.base, "menu": String(menu), "tag": tag, "target": target, "lastTag": last]
        var steps: [DeployJob.JobStep] = []
        func add(_ name: String, _ cmd: String, noCancel: Bool = false) { steps.append(.init(id: steps.count, name: name, command: cmd, noCancel: noCancel)) }
        add("Update \(c.base)", pre.branch == c.base ? "git pull --ff-only origin \(c.base)" : "git checkout \(c.base) && git pull --ff-only origin \(c.base)")
        for s in c.beforeTag ?? [] { add(Safe.fill(s.name, vals), Safe.fill(s.run, vals), noCancel: s.noCancel ?? false) }
        // The tag step checks its own result: HEAD must carry exactly the tag that the sheet showed.
        add("Create tag \(tag)", """
            before=$(git tag --points-at HEAD)
            \(Safe.fill(c.tagCommand, vals))
            after=$(git tag --points-at HEAD)
            if ! printf '%s\\n' "$after" | grep -qx '\(tag)'; then
              echo "The new tag is not \(tag). Removing the tags that this step made."
              for t in $after; do printf '%s\\n' "$before" | grep -qx "$t" || git tag -d "$t"; done
              exit 1
            fi
            """)
        add("Push tag \(tag)", Safe.fill(c.pushTagCommand ?? "git push origin {tag}", vals))
        for s in c.afterTag { add(Safe.fill(s.name, vals), Safe.fill(s.run, vals), noCancel: s.noCancel ?? false) }
        return steps
    }

    @MainActor static func run(_ job: DeployJob, pre: Preflight, config c: DeployConfig, done: @escaping () -> Void) {
        Task { @MainActor in
            var failed = false
            for i in job.steps.indices {
                if job.wasCancelled { job.steps[i].state = .skipped; continue }
                if failed { job.steps[i].state = .skipped; continue }
                let code = await job.runStep(i, cwd: pre.repoPath, shellInit: c.init_)
                if code != 0 { failed = true; job.append(job.wasCancelled ? "Stopped." : "The step failed (exit \(code)). Nothing after it ran.") }
            }
            if pre.branch != c.base && Safe.name(pre.branch.replacingOccurrences(of: "/", with: "-")) {
                let r = await Shell.run("git checkout \(pre.branch)", cwd: pre.repoPath)
                job.append(r.code == 0 ? "Switched back to \(pre.branch)." : "Could not switch back to \(pre.branch): \(r.err)")
            }
            job.state = job.wasCancelled ? .cancelled : (failed ? .failed : .succeeded)
            job.save()
            done()
        }
    }
}

// MARK: Views

struct DeployButton: View {
    @EnvironmentObject var store: Store
    let repo: String?
    var taskId: String? = nil
    let label: String
    @StateObject private var ui = Flag()

    var body: some View {
        if store.deployConfig != nil {
            // A repo's latest deploy shows here only when it belongs to this task, or when no task is known.
            let job = repo.flatMap { store.latestJob(repo: $0) }.flatMap { j in (taskId == nil || j.taskId == nil || j.taskId == taskId) ? j : nil }
            HStack(spacing: 6) {
                if let job { JobPill(job: job) }
                Button(job?.state == .running ? "Deploying…" : "Deploy") {
                    ui.on = true
                    store.setFocus(.init(kind: "deploy", id: repo ?? "", title: label, repo: repo, taskId: taskId))
                }
                    .buttonStyle(QuietButton(color: Theme.ok))
            }
            .sheet(isPresented: $ui.on) {
                DeploySheet(initialRepo: repo, taskId: taskId, label: label, close: { ui.on = false }).environmentObject(store)
            }
        }
    }
}

struct JobPill: View {
    @ObservedObject var job: DeployJob
    var body: some View {
        switch job.state {
        case .running: Pill(text: "\(job.tag) → \(job.target): \(job.currentStep?.name ?? "starting")", color: Theme.info)
        case .succeeded: Pill(text: "Deployed \(job.tag) → \(job.target)", color: Theme.ok)
        case .failed: Pill(text: "Deploy failed", color: Theme.bad)
        case .cancelled: Pill(text: "Deploy stopped", color: Theme.warn)
        }
    }
}

final class DeploySheetModel: ObservableObject {
    @Published var repo: String = ""
    @Published var pre: Preflight?
    @Published var loading = false
    @Published var bump = "minor"
    @Published var target = ""
}

struct DeploySheet: View {
    @EnvironmentObject var store: Store
    let initialRepo: String?
    let taskId: String?
    let label: String
    let close: () -> Void
    @StateObject private var m = DeploySheetModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Deploy").font(.system(size: Theme.s(18), weight: .semibold))
                Text(label).font(Theme.callout).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer()
                Button("Close") { close() }.buttonStyle(QuietButton(color: Theme.muted))
            }
            if let job = store.latestJob(repo: m.repo), job.state == .running || store.shownJob == job.id {
                JobView(job: job)
            } else {
                form
            }
        }
        .padding(20)
        .frame(minWidth: 640, idealWidth: 720, minHeight: 520, idealHeight: 640)
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        .onAppear {
            if m.repo.isEmpty { m.repo = initialRepo ?? "" }
            if let job = store.latestJob(repo: m.repo), job.state == .running { store.shownJob = job.id }
            else if !m.repo.isEmpty && m.pre == nil { check() }
        }
    }

    @ViewBuilder var form: some View {
        let c = store.deployConfig!
        HStack {
            Text("Repo").frame(width: 70, alignment: .leading).foregroundStyle(Theme.muted)
            Picker("", selection: $m.repo) {
                Text("Choose a repo").tag("")
                ForEach(c.knownRepos(), id: \.self) { Text($0).tag($0) }
            }.labelsHidden().frame(maxWidth: 280)
            Button("Check again") { check() }.buttonStyle(QuietButton(color: Theme.muted)).disabled(m.repo.isEmpty)
        }
        .onChange(of: m.repo) { _, _ in m.pre = nil; if !m.repo.isEmpty { check() } }
        if m.loading {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking the repo, the tags and the targets…").foregroundStyle(Theme.muted) }
        } else if let p = m.pre {
            VStack(alignment: .leading, spacing: 6) {
                row("Branch", p.branch == c.base ? c.base : "\(p.branch) (the deploy switches to \(c.base), then back)")
                row(c.base, p.behind > 0 ? "\(p.behind) new commit(s) on origin; the deploy pulls them first" : "up to date with origin")
                row("Last tag", p.lastTag ?? "none")
            }.font(Theme.callout)
            ForEach(p.problems, id: \.self) { Text("• " + $0).font(Theme.callout).foregroundStyle(Theme.bad) }
            if let last = p.lastTag.flatMap(SemVer.init) {
                HStack {
                    Text("Version").frame(width: 70, alignment: .leading).foregroundStyle(Theme.muted)
                    Picker("", selection: $m.bump) {
                        ForEach(["major", "minor", "patch"], id: \.self) { k in Text("\(last.bump(k))  (\(k))").tag(k) }
                    }.pickerStyle(.segmented).labelsHidden()
                }
            }
            if !p.targets.isEmpty {
                HStack(alignment: .top) {
                    Text("Target").frame(width: 70, alignment: .leading).foregroundStyle(Theme.muted)
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("", selection: $m.target) {
                            Text("Choose a target").tag("")
                            ForEach(p.targets, id: \.name) { Text($0.name).tag($0.name) }
                        }.labelsHidden().frame(maxWidth: 280)
                        if let t = p.targets.first(where: { $0.name == m.target }) {
                            ForEach(t.deployments, id: \.self) { Text($0).font(.system(size: Theme.s(11), design: .monospaced)).foregroundStyle(Theme.muted) }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            let tag = p.lastTag.flatMap(SemVer.init)?.bump(m.bump) ?? ""
            let ok = p.ready && !m.target.isEmpty && Safe.tag(tag)
            if ok {
                Text("This tags \(p.repo) \(c.base) as \(tag), pushes that tag, waits for the pipeline, and releases to \(m.target). The release cannot be stopped once it starts.")
                    .font(Theme.callout).foregroundStyle(Theme.muted)
            }
            HStack {
                Spacer()
                Button("Deploy \(tag) to \(m.target.isEmpty ? "…" : m.target)") { start(c, p, tag) }
                    .buttonStyle(PrimaryButton(color: Theme.ok)).disabled(!ok || store.isDeploying(repo: p.repo))
            }
        } else if m.repo.isEmpty {
            Text("Choose the repo to deploy.").foregroundStyle(Theme.muted)
        }
    }

    func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) { Text(k).frame(width: 70, alignment: .leading).foregroundStyle(Theme.muted); Text(v) }
    }

    func check() {
        guard let c = store.deployConfig, !m.repo.isEmpty else { return }
        m.loading = true
        let repo = m.repo
        Task { @MainActor in
            let p = await Preflight.run(repo: repo, config: c)
            guard m.repo == repo else { return }
            m.pre = p; m.loading = false
            if let d = c.defaultTargets?[repo], p.targets.contains(where: { $0.name == d }) { m.target = d }
            else if p.targets.count == 1 { m.target = p.targets[0].name }
            else { m.target = "" }
        }
    }

    func start(_ c: DeployConfig, _ p: Preflight, _ tag: String) {
        guard let steps = DeployPipeline.build(config: c, pre: p, bump: m.bump, tag: tag, target: m.target) else { return }
        store.startDeploy(DeployJob(repo: p.repo, tag: tag, target: m.target, taskId: taskId, steps: steps), pre: p, config: c)
    }
}

struct JobView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var job: DeployJob

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(job.repo) · \(job.tag) → \(job.target)").font(.system(size: Theme.s(14), weight: .semibold))
                Spacer()
                JobPill(job: job)
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(job.steps) { s in
                    HStack(spacing: 8) {
                        Image(systemName: icon(s.state)).foregroundStyle(color(s.state)).frame(width: 16)
                        Text(s.name).font(Theme.callout)
                        if s.noCancel && s.state == .running { Text("cannot be stopped").font(Theme.caption).foregroundStyle(Theme.muted) }
                    }
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(job.log.enumerated()), id: \.offset) { i, l in
                            Text(l).font(.system(size: Theme.s(11), design: .monospaced)).textSelection(.enabled).id(i)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(8).background(Theme.sunk, in: RoundedRectangle(cornerRadius: 8))
                .onChange(of: job.log.count) { _, n in proxy.scrollTo(n - 1, anchor: .bottom) }
            }
            HStack {
                if job.state == .running {
                    Button("Stop") { job.cancel() }.buttonStyle(QuietButton(color: Theme.bad)).disabled(!job.canCancel)
                    if !job.canCancel { Text("This step cannot be stopped. Wait for it to finish.").font(Theme.caption).foregroundStyle(Theme.muted) }
                } else {
                    Text(job.state == .succeeded ? "Done." : "A new try starts from the Deploy sheet, with a new check.").font(Theme.callout).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("New deploy") { store.shownJob = nil }.buttonStyle(QuietButton())
                }
            }
        }
    }

    func icon(_ s: DeployJob.StepState) -> String {
        switch s { case .pending: return "circle"; case .running: return "arrow.triangle.2.circlepath"; case .done: return "checkmark.circle.fill"; case .failed: return "xmark.octagon.fill"; case .skipped: return "minus.circle" }
    }
    func color(_ s: DeployJob.StepState) -> Color {
        switch s { case .pending, .skipped: return Theme.muted; case .running: return Theme.info; case .done: return Theme.ok; case .failed: return Theme.bad }
    }
}
