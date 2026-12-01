import Foundation
import SwiftUI

// MARK: Config

/// Go live: ask the operations team for a live deployment of a tag that is already on a test target.
/// The app runs an interactive request tool and answers its prompts from a template.
/// It writes every answer except the last one, reads the request that the tool prints for review,
/// checks it, and shows it. Only the user's "Send request" click writes the last answer.
struct GoLiveConfig: Codable {
    /// The request tool. It runs in the repo folder and reads its answers on stdin.
    var command: String
    /// A command that prints the tool's version, and the text that its output must contain.
    /// A new version can ask its questions in a new order, so the app refuses any other version.
    var versionCommand: String?
    var expectedVersion: String?
    /// Only matching targets can be picked, for example "^live".
    var targetPattern: String?
    /// Test target → its live target, to preselect.
    var targetMap: [String: String]?
    /// The tool's priority menu, in its order. {priorityNumber} is the 1-based position of the pick.
    var priorities: [String]
    /// Every answer except the last one, one line each. Placeholders: {repo}, {tag}, {target}, {priority},
    /// {priorityNumber}, {taskUrl}, {taskId}, {notes}. A {notes} line becomes the note lines.
    var answers: [String]
    /// The answer that sends the request. Only the Send request click writes it.
    var finalAnswer: String
    /// The line before the JSON block that the tool prints for review, for example "Config:".
    var reviewMarker: String
    /// JSON field → expected value (with placeholders). A list field must equal a list of that one value.
    var check: [String: String]?
    /// The JSON field to show for review, for example a list of predicted deployments. It must not be empty.
    var previewField: String?
    /// Output that means the tool is stuck, for example "Invalid choice".
    var failMarkers: [String]?
    /// Maximum minutes from start to review.
    var timeoutMinutes: Int?
}

// MARK: The guard

enum GoLiveGuard {
    /// Wraps the tool so that it never reads end-of-file from the app.
    /// Many prompt tools treat end-of-file as "yes" or as an empty answer, and would then send the request.
    /// The tool reads from a FIFO that this script keeps open. The script copies the app's stdin into it.
    /// When the app's stdin closes before the tool exits (Cancel, a crash, a quit), the script stops the tool first.
    static func script(command: String) -> String {
        """
        set -u
        fifo=$(mktemp -u "${TMPDIR:-/tmp}/golive.XXXXXX")
        mkfifo "$fifo" || exit 90
        trap 'rm -f "$fifo"' EXIT
        ( \(command) ) < "$fifo" &
        tool=$!
        exec 3>"$fifo"
        exec 4<&0
        cat <&4 >&3 &
        copier=$!
        while kill -0 "$tool" 2>/dev/null && kill -0 "$copier" 2>/dev/null; do sleep 0.2; done
        if kill -0 "$tool" 2>/dev/null; then
          pkill -TERM -P "$tool" 2>/dev/null
          kill -TERM "$tool" 2>/dev/null
          echo "GOLIVE-GUARD: input closed before the request was sent. The request tool was stopped."
          wait "$tool" 2>/dev/null
          exit 91
        fi
        kill "$copier" 2>/dev/null
        wait "$tool"; code=$?
        exec 3>&-
        exit $code
        """
    }
}

// MARK: The session

final class GoLiveSession: ObservableObject {
    enum Phase: Equatable { case idle, preparing, review, sending, sent, stopped(String) }
    @Published var phase: Phase = .idle
    @Published var log: [String] = []
    @Published var checks: [(field: String, ok: Bool, got: String)] = []
    @Published var preview = ""
    private var proc: StreamingProcess?
    private var jsonLines: [String]? = nil
    private var expected: [String: String] = [:]
    private var config: GoLiveConfig?
    private var timer: Timer?
    var job: DeployJob?

    var allChecksOK: Bool { !checks.isEmpty && checks.allSatisfy { $0.ok } && !preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Notes become plain lines. Runs of blank lines collapse to one, because blank lines can end a prompt.
    static func noteLines(_ notes: String) -> [String] {
        var out: [String] = []
        for l in notes.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n") {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.isEmpty && (out.last?.isEmpty ?? true) { continue }
            out.append(t)
        }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.isEmpty ? ["(no notes)"] : out
    }

    @MainActor func start(config c: DeployConfig, g: GoLiveConfig, repo: String, repoPath: String, tag: String, target: String,
                          priority: String, taskUrl: String, taskId: String, notes: String, job: DeployJob) {
        guard phase == .idle || { if case .stopped = phase { return true }; return false }() else { return }
        guard Safe.name(repo), Safe.tag(tag), !tag.contains("-"), Safe.name(target), let pIndex = g.priorities.firstIndex(of: priority) else {
            phase = .stopped("A value is not allowed. Check the repo, the tag and the target."); return
        }
        log = []; checks = []; preview = ""; jsonLines = nil; config = g; self.job = job
        let vals: [String: String] = ["repo": repo, "tag": tag, "target": target, "priority": priority, "priorityNumber": String(pIndex + 1),
                                      "taskUrl": taskUrl, "taskId": taskId]
        expected = (g.check ?? [:]).mapValues { Safe.fill($0, vals) }
        var lines: [String] = []
        for a in g.answers {
            if a == "{notes}" { lines += GoLiveSession.noteLines(notes) } else { lines.append(Safe.fill(a, vals).replacingOccurrences(of: "\n", with: " ")) }
        }
        phase = .preparing
        let script = GoLiveGuard.script(command: g.command)
        let p = StreamingProcess(executable: "/bin/zsh", arguments: ["-l", "-c", c.init_.isEmpty ? script : "\(c.init_)\n\(script)"], cwd: repoPath)
        p.onLine = { [weak self] l in self?.handle(l) }
        p.onExit = { [weak self] code in self?.ended(code) }
        proc = p
        do { try p.start(keepStdinOpen: true) } catch { phase = .stopped("Could not start the request tool: \(error.localizedDescription)"); return }
        for l in lines { p.write(l) }
        let minutes = Double(g.timeoutMinutes ?? 10)
        timer = Timer.scheduledTimer(withTimeInterval: minutes * 60, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .preparing || self.phase == .review else { return }
                self.abort("Stopped after \(Int(minutes)) minutes without a send.")
            }
        }
    }

    /// The user's second click: write the last answer. Stdin stays open until the tool exits.
    func send() {
        guard phase == .review, allChecksOK, let g = config else { return }
        phase = .sending
        timer?.invalidate()
        proc?.write(g.finalAnswer)
    }

    /// Closes stdin. The guard then stops the tool before it can read end-of-file.
    func abort(_ why: String = "Cancelled. No request was sent.") {
        guard phase == .preparing || phase == .review else { return }
        phase = .stopped(why)
        timer?.invalidate()
        proc?.closeInput()
        if job?.state == .running { job?.state = .cancelled; job?.append(why); job?.save() }
    }

    private func handle(_ line: String) {
        log.append(line)
        if log.count > 800 { log.removeFirst(log.count - 800) }
        guard let g = config else { return }
        if phase == .preparing, let bad = g.failMarkers?.first(where: { line.contains($0) }) {
            abort("The request tool did not accept an answer (\"\(bad)\"). No request was sent.")
            return
        }
        if phase == .preparing {
            if jsonLines == nil, line.contains(g.reviewMarker) {
                jsonLines = []
                if let i = line.range(of: g.reviewMarker), line[i.upperBound...].contains("{") { jsonLines?.append(String(line[i.upperBound...])) }
                return
            }
            if jsonLines != nil {
                jsonLines?.append(line)
                if line == "}" { review(jsonLines!.joined(separator: "\n")) }
            }
        }
    }

    private func review(_ text: String) {
        guard let start = text.firstIndex(of: "{"),
              let obj = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any] else {
            abort("Could not read the request for review. No request was sent."); return
        }
        var out: [(String, Bool, String)] = []
        for (field, want) in expected.sorted(by: { $0.key < $1.key }) {
            let got = obj[field]
            if let arr = got as? [String] { out.append((field, arr == [want], arr.joined(separator: ", "))) }
            else { let g = got.map { "\($0)" } ?? ""; out.append((field, g == want, g)) }
        }
        checks = out
        preview = (config?.previewField.flatMap { obj[$0] as? String } ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        phase = .review
        if !allChecksOK { abort("The request did not match what you chose, or it predicts no deployments. No request was sent.") }
    }

    private func ended(_ code: Int32) {
        timer?.invalidate()
        if phase == .sending {
            phase = code == 0 ? .sent : .stopped("The request tool failed (exit \(code)). Check the log before you try again.")
            if let job {
                job.state = code == 0 ? .succeeded : .failed
                job.steps = job.steps.map { var s = $0; s.state = code == 0 ? .done : .failed; return s }
                for l in log.suffix(200) { job.append(l) }
                job.save()
            }
        } else if phase == .preparing || phase == .review {
            phase = .stopped("The request tool ended before review (exit \(code)). No request was sent.")
            if job?.state == .running { job?.state = .cancelled; job?.save() }
        }
    }
}

// MARK: Views

struct GoLiveButton: View {
    @EnvironmentObject var store: Store
    let row: ItemRow
    @StateObject private var ui = Flag()

    var body: some View {
        if store.deployConfig?.goLive != nil, case .deployed(let tag, let testTarget)? = store.stage(row), !tag.contains("-") {
            Button("Go live") {
                ui.on = true
                store.setFocus(.init(kind: "golive", id: row.id, title: row.item.taskName ?? row.id, repo: row.item.repo, branch: row.item.branch, taskId: row.item.taskId))
            }
                .buttonStyle(PrimaryButton(color: Theme.accent))
                .help("Ask the operations team to deploy \(tag) to live.")
                .sheet(isPresented: $ui.on) {
                    GoLiveSheet(row: row, tag: tag, testTarget: testTarget, close: { ui.on = false }).environmentObject(store)
                }
        }
    }
}

final class GoLiveForm: ObservableObject {
    @Published var target = ""
    @Published var priority = ""
    @Published var notes = ""
    @Published var targets: [String] = []
    @Published var warnings: [String] = []
    @Published var problems: [String] = []
    @Published var checking = true
}

struct GoLiveSheet: View {
    @EnvironmentObject var store: Store
    let row: ItemRow
    let tag: String
    let testTarget: String
    let close: () -> Void
    @StateObject private var f = GoLiveForm()
    @StateObject private var s = GoLiveSession()

    var repo: String { row.item.repo ?? "" }
    var taskUrl: String { row.item.taskUrl ?? "" }
    var taskId: String { row.item.taskId ?? "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Go live").font(.system(size: Theme.s(18), weight: .semibold))
                Text("\(repo) \(tag)").font(Theme.callout).foregroundStyle(Theme.muted)
                Spacer()
                Button("Close") { s.abort(); close() }.buttonStyle(QuietButton(color: Theme.muted))
            }
            switch s.phase {
            case .idle: form
            case .preparing:
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Preparing the request. Nothing is sent yet.").foregroundStyle(Theme.muted) }
                Button("Cancel") { s.abort() }.buttonStyle(QuietButton(color: Theme.bad))
                logView
            case .review, .sending: reviewView
            case .sent:
                Text("Sent. The operations team has the request for \(repo) \(tag) at \(f.target). Ops does the deployment.").foregroundStyle(Theme.ok)
                logView
            case .stopped(let why):
                Text(why).foregroundStyle(Theme.bad)
                Button("Back") { s.phase = .idle }.buttonStyle(QuietButton())
                logView
            }
        }
        .padding(20)
        .frame(minWidth: 680, idealWidth: 760, minHeight: 560, idealHeight: 700)
        .background(Theme.bg).foregroundStyle(Theme.ink)
        .onAppear { check() }
        .onDisappear { s.abort() }
    }

    @ViewBuilder var form: some View {
        let g = store.deployConfig!.goLive!
        if f.checking {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking the tool, the tag and the targets…").foregroundStyle(Theme.muted) }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("On test").frame(width: 80, alignment: .leading).foregroundStyle(Theme.muted); Text("\(tag) → \(testTarget)") }
                HStack {
                    Text("Live target").frame(width: 80, alignment: .leading).foregroundStyle(Theme.muted)
                    Picker("", selection: $f.target) {
                        Text("Choose a target").tag("")
                        ForEach(f.targets, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().frame(maxWidth: 300)
                }
                HStack {
                    Text("Priority").frame(width: 80, alignment: .leading).foregroundStyle(Theme.muted)
                    Picker("", selection: $f.priority) { ForEach(g.priorities, id: \.self) { Text($0).tag($0) } }.labelsHidden().frame(maxWidth: 300)
                }
                HStack(alignment: .top) {
                    Text("Notes").frame(width: 80, alignment: .leading).foregroundStyle(Theme.muted)
                    TextEditor(text: $f.notes).font(Theme.callout).scrollContentBackground(.hidden).frame(minHeight: 90).padding(6)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
                }
                Text("For ops: what changed in this version, and anything they must know.").font(Theme.caption).foregroundStyle(Theme.muted).padding(.leading, 88)
            }
            ForEach(f.problems, id: \.self) { Text("• " + $0).foregroundStyle(Theme.bad).font(Theme.callout) }
            ForEach(f.warnings, id: \.self) { Text("• " + $0).foregroundStyle(Theme.warn).font(Theme.callout) }
            Spacer(minLength: 0)
            HStack {
                Text("Next, the app prepares the request and shows it to you. Nothing is sent until you click Send request.").font(Theme.caption).foregroundStyle(Theme.muted)
                Spacer()
                Button("Prepare request") { prepare() }
                    .buttonStyle(PrimaryButton())
                    .disabled(!f.problems.isEmpty || f.target.isEmpty || f.priority.isEmpty || f.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @ViewBuilder var reviewView: some View {
        Text("Check the request. It goes to the operations team as a ClickUp task and a Slack post.").font(Theme.callout)
        VStack(alignment: .leading, spacing: 3) {
            ForEach(s.checks, id: \.field) { c in
                HStack(spacing: 6) {
                    Image(systemName: c.ok ? "checkmark.circle.fill" : "xmark.octagon.fill").foregroundStyle(c.ok ? Theme.ok : Theme.bad)
                    Text(c.field).foregroundStyle(Theme.muted).frame(width: 120, alignment: .leading)
                    Text(c.got).font(.system(size: Theme.s(12), design: .monospaced)).lineLimit(2)
                }
            }
        }
        Text("PREDICTED DEPLOYMENTS").font(.system(size: Theme.s(10), weight: .semibold)).kerning(0.9).foregroundStyle(Theme.muted)
        ScrollView { Text(s.preview).font(.system(size: Theme.s(11), design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
            .frame(maxHeight: 180).padding(8).background(Theme.sunk, in: RoundedRectangle(cornerRadius: 8))
        Spacer(minLength: 0)
        HStack {
            Button("Cancel") { s.abort() }.buttonStyle(QuietButton(color: Theme.bad)).disabled(s.phase == .sending)
            Spacer()
            if s.phase == .sending { ProgressView().controlSize(.small); Text("Sending… (the tool may first wait for the pipeline)").foregroundStyle(Theme.muted) }
            Button("Send request") { s.send() }.buttonStyle(PrimaryButton(color: Theme.ok)).disabled(!s.allChecksOK || s.phase != .review)
        }
    }

    var logView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(s.log.enumerated()), id: \.offset) { _, l in Text(l).font(.system(size: Theme.s(11), design: .monospaced)).textSelection(.enabled) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(8).background(Theme.sunk, in: RoundedRectangle(cornerRadius: 8))
    }

    func check() {
        guard let c = store.deployConfig, let g = c.goLive else { return }
        f.priority = f.priority.isEmpty ? (g.priorities.first ?? "") : f.priority
        if f.notes.isEmpty, let sum = row.item.summary { f.notes = sum }
        Task { @MainActor in
            var problems: [String] = [], warnings: [String] = []
            guard let path = c.repoPath(repo) else { f.problems = ["Could not find \(repo) in the repo folders."]; f.checking = false; return }
            if let vc = g.versionCommand, let want = g.expectedVersion {
                let r = await Shell.run(vc, cwd: path, shellInit: c.init_, timeout: 30)
                if !(r.out + r.err).contains(want) { problems.append("The request tool is not version \(want). Its questions may have changed, so the app does not run it.") }
            }
            let remoteTag = await Shell.run("git ls-remote --tags origin refs/tags/\(tag)", cwd: path, shellInit: c.init_, timeout: 30)
            if remoteTag.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { problems.append("Tag \(tag) is not on origin.") }
            let tagCommit = await Shell.run("git rev-list -n1 \(tag)", cwd: path).out.trimmingCharacters(in: .whitespacesAndNewlines)
            let rel = await Shell.run("git ls-remote origin refs/heads/release/\(testTarget)", cwd: path, shellInit: c.init_, timeout: 30).out.split(separator: "\t").first.map(String.init) ?? ""
            if !tagCommit.isEmpty && rel != tagCommit { warnings.append("release/\(testTarget) on origin no longer points at \(tag). Someone may have released something newer to test.") }
            let all = await Preflight.loadTargets(repo: repo, path: path, config: DeployConfig(shellInit: c.shellInit, repoRoots: c.repoRoots, baseBranch: c.baseBranch,
                targetPattern: g.targetPattern ?? "^live", defaultTargets: nil, targets: c.targets, staticTargets: nil, versionMenu: nil, tagCommand: "", pushTagCommand: nil,
                beforeTag: nil, afterTag: [], checkTools: nil, goLive: nil))
            f.targets = all.map { $0.0 }
            if f.targets.isEmpty { problems.append("No live target is listed for \(repo).") }
            if let mapped = g.targetMap?[testTarget], f.targets.contains(mapped) { f.target = mapped }
            if let prev = store.goLiveJobs[repo], prev.state == .succeeded, prev.tag == tag {
                warnings.append("A go-live request for \(tag) to \(prev.target) was already sent on \(prev.startedAt.formatted(date: .abbreviated, time: .shortened)).")
            }
            f.problems = problems; f.warnings = warnings; f.checking = false
        }
    }

    func prepare() {
        guard let c = store.deployConfig, let g = c.goLive, let path = c.repoPath(repo) else { return }
        let job = DeployJob(repo: repo, tag: tag, target: f.target, taskId: row.item.taskId, kind: "golive",
                            steps: [.init(id: 0, name: "Request go live", command: g.command, noCancel: false)])
        store.goLiveJobs[repo] = job
        s.start(config: c, g: g, repo: repo, repoPath: path, tag: tag, target: f.target, priority: f.priority,
                taskUrl: taskUrl, taskId: taskId, notes: f.notes, job: job)
    }
}
