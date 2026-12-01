import SwiftUI

enum Tab: String, CaseIterable { case now = "Now", review = "To review", queue = "Queue" }

struct ContentView: View {
    @EnvironmentObject var store: Store
    @AppStorage("tab") private var tabRaw = Tab.now.rawValue
    @StateObject private var syncLog = Flag()
    @AppStorage("claudePanel") private var showPanel = false
    @AppStorage(Theme.scaleKey) private var textScale = 1.25
    private var tab: Tab { Tab(rawValue: tabRaw) ?? .now }

    var body: some View {
        let s = store.snapshot
        let needs = Board.needs(s, done: Set(s.items.filter { store.stage($0)?.isDone == true }.map { $0.id }))
        HStack(spacing: 0) {
        VStack(alignment: .leading, spacing: 0) {
            header(needs: needs, s: s)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch tab {
                    case .now: NowView(needs: needs, goToReview: { tabRaw = Tab.review.rawValue })
                    case .review: ReviewView()
                    case .queue: QueueView()
                    }
                    if !s.problems.isEmpty {
                        Text("Some files could not be read: " + s.problems.joined(separator: "; "))
                            .font(Theme.caption).foregroundStyle(Theme.warn)
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        if showPanel {
            Rectangle().fill(Theme.line).frame(width: 1)
            ClaudePanel()
        }
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        // The default size for text with no font of its own, and larger controls (pickers, segmented tabs).
        .font(.system(size: Theme.bodySize))
        .controlSize(.large)
        // Redraw everything when the text size changes.
        .id(textScale)
        .onAppear { store.tab = tab.rawValue }
        .onChange(of: tabRaw) { _, t in store.tab = t }
    }

    @ViewBuilder func header(needs: [Need], s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Circle().trim(from: 0.04, to: 0.93)
                    .stroke(Theme.accent.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-70))
                    .frame(width: 34, height: 34)
                Text("Active Work").font(.system(size: Theme.s(28), weight: .regular))
                Spacer()
                if let run = store.agentRun(.run, "status-sync") {
                    AgentStatusPill(run: run)
                    Button("Log") { syncLog.on = true }.buttonStyle(QuietButton(color: Theme.info))
                }
                Button(showPanel ? "Hide Claude" : "Claude") { showPanel.toggle() }
                    .buttonStyle(QuietButton(color: Theme.accent))
                    .keyboardShortcut("j", modifiers: .command)
                    .help("Opens a chat with Claude at the side (⌘J).")
                Button(store.agentRun(.run, "status-sync")?.isRunning == true ? "Syncing…" : "Sync now") {
                    store.startAgent(.run, taskId: "status-sync", title: "Sync ClickUp statuses", prompt: "Sync my task statuses.")
                }
                .buttonStyle(QuietButton())
                .disabled(store.agentRun(.run, "status-sync")?.isRunning == true)
                .help("Runs the status sync now: ClickUp statuses move forward from git, and the lanes update.")
                .sheet(isPresented: $syncLog.on) {
                    if let run = store.agentRun(.run, "status-sync") { AgentLogSheet(run: run, close: { syncLog.on = false }) }
                }
            }
            HStack(spacing: 22) {
                stat(needs.count, "need you", needs.isEmpty ? Theme.ok : Theme.accent)
                stat(Board.running(s).count, "agents running", Theme.info)
                stat(s.queue.filter { $0.status == "ready" }.count, "ready to run", Theme.ok)
                stat(s.work.filter { $0.lane == "active" }.count, "active tasks", Theme.ink)
            }
            Picker("", selection: $tabRaw) {
                ForEach(Tab.allCases, id: \.self) { t in
                    Text(t == .now && !needs.isEmpty ? "Now (\(needs.count))" : t.rawValue).tag(t.rawValue)
                }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
        }
        .padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 12)
        .frame(maxWidth: 820, alignment: .leading)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    func stat(_ n: Int, _ label: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text("\(n)").font(.system(size: Theme.s(15), weight: .semibold)).monospacedDigit().foregroundStyle(color)
            Text(label).font(.system(size: Theme.s(13))).foregroundStyle(Theme.muted)
        }
    }
}

// MARK: Sections that fold

struct FoldSection<Content: View>: View {
    let key: String
    let title: String
    let count: Int
    var sub: String = ""
    @AppStorage("collapsed") private var collapsed = ""
    @ViewBuilder var content: Content

    var isOpen: Bool { !collapsed.split(separator: ",").map(String.init).contains(key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                var set = Set(collapsed.split(separator: ",").map(String.init))
                if set.contains(key) { set.remove(key) } else { set.insert(key) }
                collapsed = set.sorted().joined(separator: ",")
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "chevron.down").font(.system(size: Theme.s(10), weight: .semibold))
                        .rotationEffect(.degrees(isOpen ? 0 : -90))
                    Text(title.uppercased()).font(.system(size: Theme.s(11), weight: .semibold)).kerning(0.9)
                    Text("\(count)").font(.system(size: Theme.s(11), weight: .semibold)).foregroundStyle(Theme.ink)
                    if !sub.isEmpty { Text("— " + sub).font(.system(size: Theme.s(12))) }
                }
                .foregroundStyle(Theme.muted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen { content }
        }
    }
}

// MARK: Now

struct NowView: View {
    @EnvironmentObject var store: Store
    let needs: [Need]
    let goToReview: () -> Void

    var body: some View {
        let s = store.snapshot
        VStack(alignment: .leading, spacing: 22) {
            FoldSection(key: "needs", title: "Needs you", count: needs.count) {
                if needs.isEmpty {
                    Text("All is calm. Nothing needs you right now.")
                        .foregroundStyle(Theme.accent).padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 14))
                } else {
                    ForEach(needs) { n in NeedRow(need: n, goToReview: goToReview) }
                }
            }
            let running = Board.running(s)
            FoldSection(key: "running", title: "Agents running", count: running.count) {
                if running.isEmpty {
                    Text("No agents are running. The executor checks for ready tasks every 10 minutes on workdays, 8 AM to 7 PM. Use Run now in Queue to start one at once.").font(Theme.callout).foregroundStyle(Theme.muted)
                } else {
                    ForEach(running) { q in QueueRowView(row: q) }
                }
            }
            if s.work.isEmpty {
                Card { Text("No tasks synced yet. The status sync fills this list from ClickUp each hour.").foregroundStyle(Theme.muted) }
            }
            ForEach(Board.lanes, id: \.key) { lane in
                let rows = s.work.filter { ($0.lane ?? "active") == lane.key }
                if !rows.isEmpty {
                    FoldSection(key: "lane-" + lane.key, title: lane.title, count: rows.count, sub: lane.sub) {
                        ForEach(rows) { w in WorkRow(task: w) }
                    }
                }
            }
            if let t = store.lastLoad {
                Text("Updated at \(t.formatted(date: .omitted, time: .shortened)).").font(Theme.caption).foregroundStyle(Theme.muted)
            }
        }
    }
}

struct NeedRow: View {
    @EnvironmentObject var store: Store
    let need: Need
    let goToReview: () -> Void
    @StateObject private var ui = Flag()
    @StateObject private var chat = Flag()

    var tone: Color { need.tone == .bad ? Theme.bad : need.tone == .warn ? Theme.warn : Theme.accent }

    var body: some View {
        Card(stripe: tone) {
            HStack(alignment: .top) {
                TaskTitle(name: need.name, url: need.url)
                Spacer(minLength: 12)
                HStack(spacing: 8) {
                    if let id = need.refineTaskId {
                        BriefButton(taskId: id)
                        if let run = store.agentRun(.chat, id) { AgentStatusPill(run: run) }
                        Button(store.agentRun(.chat, id)?.isRunning == true ? "Open chat" : "Refine") {
                            store.refine(id, title: need.name); chat.on = true
                            store.setFocus(.init(kind: "refine", id: id, title: need.name, taskId: id))
                        }
                        .buttonStyle(PrimaryButton())
                        .help("Chat with the refiner here. The brief updates as you answer.")
                        .sheet(isPresented: $chat.on) {
                            if let run = store.agentRun(.chat, id) { RefineSheet(run: run, close: { chat.on = false }).environmentObject(store) }
                        }
                        Button(ui.on ? "Copied" : "Copy") {
                            store.copy("/refine " + id); ui.on = true
                            let flag = ui
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { flag.on = false }
                        }.buttonStyle(QuietButton())
                    }
                    if let u = need.openUrl { Button("Create pull request") { store.open(u) }.buttonStyle(PrimaryButton()) }
                    if need.goToReview { Button("Review →") { goToReview() }.buttonStyle(QuietButton()) }
                }
            }
            Text(need.what).font(Theme.callout).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct TaskTitle: View {
    @EnvironmentObject var store: Store
    let name: String
    let url: String?
    var body: some View {
        if let url, url.hasPrefix("https://") {
            Button {
                store.open(url)
                if let id = url.split(separator: "/").last.map(String.init) { store.setFocus(.init(kind: "task", id: id, title: name, taskId: id)) }
            } label: {
                Text(name).font(.system(size: Theme.s(14), weight: .semibold)).multilineTextAlignment(.leading)
            }.buttonStyle(.plain).help(url)
        } else {
            Text(name).font(.system(size: Theme.s(14), weight: .semibold))
        }
    }
}

struct WorkRow: View {
    @EnvironmentObject var store: Store
    let task: WorkTask
    var body: some View {
        let quiet = task.lane == "parked" || task.lane == "watching"
        Card(stripe: Theme.lane(task.lane), quiet: quiet) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    TaskTitle(name: task.taskName ?? task.taskId, url: task.taskUrl)
                    Text(task.taskId).font(.system(size: Theme.s(11), design: .monospaced)).foregroundStyle(Theme.muted)
                }
                Spacer()
                BriefButton(taskId: task.taskId)
                if let st = task.clickupStatus, !st.isEmpty { Pill(text: st, color: Theme.status(st)) }
            }
            if task.lane == "waiting" {
                // Code complete or in review: offer a deploy. The repo comes from the task's result, when there is one.
                let repo = store.snapshot.items.first { $0.item.taskId == task.taskId }?.item.repo
                HStack {
                    if let st = store.stage(taskId: task.taskId), st == .merged { Pill(text: st.label, color: st.color) }
                    Spacer()
                    if let row = store.snapshot.items.first(where: { $0.item.taskId == task.taskId && $0.state == "approved" }) { GoLiveButton(row: row) }
                    DeployButton(repo: repo, taskId: task.taskId, label: task.taskName ?? task.taskId)
                }
            }
            if let b = task.blockedBy, !b.isEmpty { Text(b).font(Theme.callout).foregroundStyle(Theme.bad) }
            if let a = task.agent, !a.isEmpty { Text("Agent: " + a).font(Theme.callout).foregroundStyle(Theme.info) }
            if let n = task.note, !n.isEmpty { Text(n).font(Theme.callout).foregroundStyle(Theme.muted) }
        }
    }
}

// MARK: Queue

struct QueueRowView: View {
    @EnvironmentObject var store: Store
    let row: QueueRow
    @StateObject private var log = Flag()
    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                Text(row.position.map(String.init) ?? "–").font(.system(size: Theme.s(15), weight: .semibold)).monospacedDigit()
                    .foregroundStyle(row.status == "ready" ? Theme.accent : Theme.muted).frame(width: 24, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    TaskTitle(name: row.taskName, url: row.taskUrl)
                    let spec = [row.repo, row.size, row.mode, [row.model, row.effort.map { $0 + " effort" }].compactMap { $0 }.joined(separator: " ")]
                        .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                    if !spec.isEmpty { Text(spec).font(.system(size: Theme.s(11), design: .monospaced)).foregroundStyle(Theme.muted) }
                    if let q = row.openQuestions.first, row.status != "ready", row.status != "done" {
                        Text("Open question: " + q).font(Theme.callout).foregroundStyle(Theme.muted).lineLimit(3)
                    }
                }
                Spacer()
                BriefButton(taskId: row.taskId)
                if let run = store.agentRun(.run, row.taskId) {
                    AgentStatusPill(run: run)
                    Button("Log") { log.on = true }.buttonStyle(QuietButton(color: Theme.info))
                        .sheet(isPresented: $log.on) { AgentLogSheet(run: run, close: { log.on = false }) }
                }
                if row.status == "ready" && store.agentRun(.run, row.taskId)?.isRunning != true {
                    Button("Run now") { store.runNow(row.taskId, title: row.taskName); log.on = true }
                        .buttonStyle(PrimaryButton(color: Theme.ok))
                        .help("Runs the executor for this task now, in the background. Its result appears in To review.")
                }
                Pill(text: label(row.status), color: Theme.status(row.status))
            }
        }
    }
    func label(_ s: String) -> String {
        ["ready": "Ready", "taken": "Running", "draft": "Draft", "parked": "Parked", "done": "Done", "missing": "No brief"][s] ?? s
    }
}

struct QueueView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        let q = store.snapshot.queue
        VStack(alignment: .leading, spacing: 22) {
            Text("The executor takes the ready tasks from the top within 10 minutes, on workdays. Run now starts one at once, here in the app. To add a task or answer its open questions, use Refine.")
                .font(Theme.callout).foregroundStyle(Theme.muted)
            if q.isEmpty { Card { Text("The queue is empty.").foregroundStyle(Theme.muted) } }
            group("next", "Next up", q.filter { $0.status == "ready" })
            group("run", "Running now", q.filter { $0.status == "taken" })
            group("wait", "Waiting", q.filter { ["draft", "parked", "missing"].contains($0.status) })
            group("done", "Done", q.filter { $0.status == "done" })
        }
    }
    @ViewBuilder func group(_ key: String, _ title: String, _ rows: [QueueRow]) -> some View {
        if !rows.isEmpty {
            FoldSection(key: "queue-" + key, title: title, count: rows.count) { ForEach(rows) { QueueRowView(row: $0) } }
        }
    }
}

// MARK: To review

struct ReviewView: View {
    @EnvironmentObject var store: Store
    @AppStorage("reviewFilter") private var filter = "new"
    static let filters: [(String, String)] = [("new", "To review"), ("needs-work", "Needs work"), ("approved", "Approved"), ("on-hold", "On hold"), ("rejected", "Rejected"), ("done", "Done"), ("all", "All")]

    var body: some View {
        let items = store.snapshot.items
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                ForEach(Self.filters, id: \.0) { f in
                    let n = f.0 == "all" ? items.count : items.filter { $0.state == f.0 }.count
                    Button { filter = f.0 } label: {
                        Text("\(f.1) \(n)").font(.system(size: Theme.s(12), weight: .medium))
                            .padding(.horizontal, 11).padding(.vertical, 4)
                            .foregroundStyle(filter == f.0 ? Theme.bg : Theme.muted)
                            .background(filter == f.0 ? Theme.accent : Color.clear, in: Capsule())
                            .overlay(Capsule().stroke(filter == f.0 ? Theme.accent : Theme.line, lineWidth: 1))
                    }.buttonStyle(.plain)
                }
            }
            let shown = items.filter { filter == "all" || $0.state == filter }
            if shown.isEmpty {
                Card { Text(filter == "new" ? "You reviewed everything. New items appear after the next run." : "No items have this status.").foregroundStyle(Theme.muted) }
            }
            ForEach(shown) { ItemCard(row: $0) }
        }
    }
}

struct ItemCard: View {
    @EnvironmentObject var store: Store
    let row: ItemRow
    @StateObject private var ui = ItemUI()

    var body: some View {
        let i = row.item
        Card {
            Button {
                ui.open.toggle()
                if ui.open { store.setFocus(.init(kind: "result", id: row.id, title: i.taskName ?? row.id, repo: i.repo, branch: i.branch, taskId: i.taskId)) }
            } label: {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(i.taskName ?? i.taskId ?? row.id).font(.system(size: Theme.s(14), weight: .semibold)).multilineTextAlignment(.leading)
                        Text([i.repo, i.branch, i.runDate].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: Theme.s(11), design: .monospaced)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    HStack(spacing: 6) {
                        if row.state == "new" {
                            if let k = i.kind { Pill(text: k == "proposal" ? "Proposal only" : "Code change", color: Theme.info) }
                            if let v = i.verdict { Pill(text: verdictLabel(v), color: v == "ready" ? Theme.ok : v == "needs-changes" ? Theme.warn : Theme.bad) }
                        } else if let st = store.stage(row) {
                            Pill(text: st.label, color: st.color)
                        } else {
                            Pill(text: decisionLabel(row.state), color: decisionColor(row.state))
                        }
                    }
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !ui.open, let s = i.summary { Text(s).font(Theme.callout).foregroundStyle(Theme.muted).lineLimit(2) }
            if row.state == "approved", store.stage(row)?.isDone == true {
                HStack {
                    Text("Nothing else to do? Mark it done to clear it from Approved.").font(Theme.caption).foregroundStyle(Theme.muted)
                    Spacer()
                    Button("Mark done") { store.decide(row, "done", note: row.decision?.note ?? "") }.buttonStyle(QuietButton(color: Theme.ok))
                }
            }
            if row.state == "approved", let repo = i.repo {
                HStack { Spacer(); GoLiveButton(row: row); DeployButton(repo: repo, taskId: i.taskId, label: i.taskName ?? repo) }
            }
            let done = store.stage(row)?.isDone ?? false
            if let pr = i.prUrl, pr.hasPrefix("https://"), !(done && i.shipStatus == "pr-link") {
                HStack(spacing: 10) {
                    Button(done ? "View pull request" : (i.shipStatus == "pr-link" && i.prCreated != true ? "Create pull request" : "Open pull request")) { store.open(pr) }
                        .buttonStyle(done ? AnyButtonStyle(QuietButton()) : AnyButtonStyle(PrimaryButton()))
                        .help(pr)
                    Text(prLabel(pr)).font(.system(size: Theme.s(11), design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            if ui.open { detail(i) }
        }
        .opacity(row.state == "new" ? 1 : 0.85)
    }

    @ViewBuilder func detail(_ i: Item) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Divider()
            if let s = i.summary { section("Summary") { Text(s).textSelection(.enabled) } }
            if let pr = i.prUrl {
                section("Pull request") {
                    Button(pr) { store.open(pr) }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                    if let n = i.shipNote, !n.isEmpty { Text(n).font(Theme.callout).foregroundStyle(Theme.muted) }
                }
            } else if let n = i.shipNote, !n.isEmpty { section("Ship note") { Text(n).font(Theme.callout) } }
            section("Where") {
                copyLine("Branch", i.branch)
                copyLine("Worktree", i.worktree)
                copyLine("Proposal file", i.proposalPath)
                if let url = i.taskUrl { Button("Open the ClickUp task") { store.open(url) }.buttonStyle(.plain).foregroundStyle(Theme.accent) }
            }
            section("Reviewer findings") {
                let f = i.findings ?? []
                if f.isEmpty {
                    Text(i.verdict == "ready" ? "No open findings. The reviewer passed this change." : "No findings recorded.").font(Theme.callout).foregroundStyle(Theme.muted)
                }
                ForEach(Array(f.enumerated()), id: \.offset) { _, x in
                    HStack(alignment: .top, spacing: 8) {
                        Pill(text: x.severity ?? "note", color: x.severity == "high" ? Theme.bad : x.severity == "medium" ? Theme.warn : Theme.info)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(x.location ?? "").font(.system(size: Theme.s(11), design: .monospaced)).foregroundStyle(Theme.muted)
                            Text(x.problem ?? "").font(Theme.callout)
                        }
                    }
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if let p = i.proposal, !p.isEmpty {
                section("Proposal") {
                    MarkdownView(markdown: p)
                        .frame(height: 520)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                    if let path = i.proposalPath {
                        Button("Open the proposal file") { store.openFile(URL(fileURLWithPath: path)) }.buttonStyle(.plain).font(Theme.caption).foregroundStyle(Theme.accent)
                    }
                }
            }
            section("Your decision") {
                Text("Your note. The next executor run reads it for “Needs work”. “Approve” lets the shipper push the branch and open a draft PR within the hour. “On hold” keeps the work, and the agents leave it alone.")
                    .font(Theme.caption).foregroundStyle(Theme.muted)
                TextEditor(text: $ui.note)
                    .font(Theme.callout).scrollContentBackground(.hidden)
                    .frame(minHeight: 60).padding(6)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
                    .onAppear { if !ui.loaded { ui.note = row.decision?.note ?? ""; ui.loaded = true } }
                HStack(spacing: 8) {
                    Button("Approve") { store.decide(row, "approved", note: ui.note) }.buttonStyle(PrimaryButton(color: Theme.ok))
                    Button("Needs work") { store.decide(row, "needs-work", note: ui.note) }.buttonStyle(QuietButton(color: Theme.warn))
                    Button("On hold") { store.decide(row, "on-hold", note: ui.note) }.buttonStyle(QuietButton(color: Theme.info))
                    if row.state != "new" && row.state != "done" {
                        Button("Done") { store.decide(row, "done", note: ui.note) }.buttonStyle(QuietButton(color: Theme.muted))
                            .help("Nothing else to do. The result moves to the Done filter, and no job acts on it.")
                    }
                    Button("Reject") { store.decide(row, "rejected", note: ui.note) }.buttonStyle(QuietButton(color: Theme.bad))
                    if row.state != "new" { Button("Move back to review") { store.decide(row, "new", note: ui.note) }.buttonStyle(QuietButton(color: Theme.muted)) }
                    if let f = store.flash[row.id] { Text(f).font(Theme.caption).foregroundStyle(Theme.muted) }
                }
            }
        }
    }

    @ViewBuilder func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.system(size: Theme.s(10), weight: .semibold)).kerning(0.9).foregroundStyle(Theme.muted)
            c()
        }
    }

    @ViewBuilder func copyLine(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(spacing: 8) {
                Text(label).font(Theme.caption).foregroundStyle(Theme.muted).frame(width: 90, alignment: .leading)
                Text(value).font(.system(size: Theme.s(11), design: .monospaced)).textSelection(.enabled).lineLimit(2)
                Button("Copy") { store.copy(value) }.buttonStyle(.plain).font(Theme.caption).foregroundStyle(Theme.accent)
            }
        }
    }

    /// A short label for a pull request link, such as "github.com/org/repo/pull/12".
    func prLabel(_ url: String) -> String {
        guard let c = URLComponents(string: url), let host = c.host else { return url }
        let path = c.path.replacingOccurrences(of: "/pull-requests/new", with: " (new)")
        return host.replacingOccurrences(of: "www.", with: "") + path
    }

    func verdictLabel(_ v: String) -> String { ["ready": "Reviewer: ready", "needs-changes": "Open findings", "stuck": "Stuck", "failed": "Run failed"][v] ?? v }
    func decisionLabel(_ d: String) -> String { ["approved": "Approved", "needs-work": "Needs work", "on-hold": "On hold", "rejected": "Rejected", "done": "Done"][d] ?? d }
    func decisionColor(_ d: String) -> Color { ["approved": Theme.ok, "needs-work": Theme.warn, "on-hold": Theme.info, "rejected": Theme.bad, "done": Theme.muted][d] ?? Theme.muted }
    func shipLabel(_ s: String) -> String { ["pr-open": "Draft PR open", "pr-link": "PR link ready", "failed": "Ship failed", "not-needed": "No PR needed"][s] ?? s }
}

/// View state held in objects, because the command line tools lack the SwiftUI @State macro plugin.
final class Flag: ObservableObject { @Published var on = false }
final class ItemUI: ObservableObject {
    @Published var open = false
    @Published var note = ""
    @Published var loaded = false
}

// MARK: Briefs

/// Shows "Brief" when the task has a brief in ~/.claude/overnight/ready/, and opens it in a sheet.
struct BriefButton: View {
    @EnvironmentObject var store: Store
    let taskId: String
    @StateObject private var ui = Flag()

    var body: some View {
        if store.loader.briefURL(taskId) != nil {
            Button("Brief") {
                ui.on = true
                let name = store.loader.briefText(taskId).map { Loader.frontMatter($0).0["task_name"] ?? taskId } ?? taskId
                store.setFocus(.init(kind: "brief", id: taskId, title: name, taskId: taskId))
            }
                .buttonStyle(QuietButton())
                .sheet(isPresented: $ui.on) {
                    BriefSheet(taskId: taskId, close: { ui.on = false }).environmentObject(store)
                }
        }
    }
}

struct BriefSheet: View {
    @EnvironmentObject var store: Store
    let taskId: String
    let close: () -> Void

    var body: some View {
        let url = store.loader.briefURL(taskId)
        let text = store.loader.briefText(taskId) ?? "The brief file is gone."
        let (front, body) = Loader.frontMatter(text)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(front["task_name"] ?? taskId).font(.system(size: Theme.s(17), weight: .semibold))
                    Text([front["status"], front["size"], front["mode"], front["repo"].map { ($0 as NSString).lastPathComponent }]
                            .compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: Theme.s(11), design: .monospaced)).foregroundStyle(Theme.muted)
                }
                Spacer()
                if let url {
                    Button("Open in editor") { store.openFile(url) }.buttonStyle(QuietButton())
                    Button("Show in Finder") { store.reveal(url) }.buttonStyle(QuietButton(color: Theme.muted))
                }
                Button("Done") { close() }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
            }
            Divider()
            MarkdownView(markdown: body)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
            if let qs = Optional(Loader.openQuestions(body)), !qs.isEmpty {
                Text("\(qs.count) open question\(qs.count == 1 ? "" : "s"). To answer them, close this and click Refine in Claude.")
                    .font(Theme.caption).foregroundStyle(Theme.warn)
            }
        }
        .padding(20)
        .frame(minWidth: 640, idealWidth: 720, minHeight: 520, idealHeight: 680)
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
    }
}

/// Lets a view pick a button style at run time.
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ s: S) { make = { AnyView(s.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
