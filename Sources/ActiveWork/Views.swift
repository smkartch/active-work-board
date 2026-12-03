import SwiftUI

enum Page: String { case home = "Projects", decide = "Decide", daily = "Daily" }

/// View state held in objects, because the command line tools lack the SwiftUI @State macro plugin.
final class Flag: ObservableObject { @Published var on = false }
final class TextBox: ObservableObject { @Published var text = "" }

struct ContentView: View {
    @EnvironmentObject var store: Store
    @AppStorage("page") private var pageRaw = Page.home.rawValue
    /// The task that the detail panel shows. Empty when the panel is closed.
    @AppStorage("selectedTask") private var selected = ""
    @StateObject private var syncLog = Flag()
    @AppStorage("claudePanel") private var showPanel = false
    @AppStorage(Theme.scaleKey) private var textScale = 1.25
    private var page: Page { Page(rawValue: pageRaw) ?? .home }

    var body: some View {
        let tasks = store.tasks()
        let cards = store.decideCards(tasks: tasks)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                header(cards: cards)
                switch page {
                case .home:
                    HStack(spacing: 0) {
                        ScrollView {
                            HomeView(tasks: tasks, cards: cards, select: { select($0, tasks) }, decide: { pageRaw = Page.decide.rawValue }, selected: selected)
                                .padding(.horizontal, 24).padding(.vertical, 20)
                                .frame(maxWidth: 820, alignment: .leading)
                                .frame(maxWidth: .infinity)
                        }
                        .frame(minWidth: 460)
                        if let t = tasks[selected] {
                            Rectangle().fill(Theme.line).frame(width: 1)
                            TaskDetail(task: t, close: { selected = "" })
                                .frame(minWidth: 400, idealWidth: 480, maxWidth: 600)
                                .id(t.id)
                        }
                    }
                case .decide:
                    DecideView(cards: cards, leave: { pageRaw = Page.home.rawValue }, openTask: { id in
                        selected = id; pageRaw = Page.home.rawValue
                    })
                case .daily:
                    // The newspaper page scrolls itself and uses the full width for its columns.
                    DailyView()
                }
            }
            .overlay(alignment: .bottom) { UndoBar() }
            if showPanel {
                Rectangle().fill(Theme.line).frame(width: 1)
                ClaudePanel()
            }
        }
        .background(Theme.bg)
        .foregroundStyle(Theme.ink)
        // The default size for text with no font of its own, and larger controls.
        .font(.system(size: Theme.bodySize))
        .controlSize(.large)
        // Redraw everything when the text size changes.
        .id(textScale)
        .onAppear { store.tab = page.rawValue }
        .onChange(of: pageRaw) { _, t in store.tab = t }
    }

    func select(_ id: String, _ tasks: [String: TaskInfo]) {
        selected = selected == id ? "" : id
        if let t = tasks[id], !selected.isEmpty {
            store.setFocus(.init(kind: "task", id: t.id, title: t.name, repo: t.repo, branch: t.latest?.item.branch, taskId: t.id))
        }
    }

    @ViewBuilder func header(cards: [DecideCard]) -> some View {
        HStack(spacing: 14) {
            Circle().trim(from: 0.04, to: 0.93)
                .stroke(Theme.accent.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-70))
                .frame(width: 30, height: 30)
            Text("Active Work").font(.system(size: Theme.s(24), weight: .regular))
            Spacer(minLength: 12)
            PageButton(title: "Projects", selected: page == .home) { pageRaw = Page.home.rawValue }
                .keyboardShortcut("1", modifiers: .command)
            PageButton(title: cards.isEmpty ? "Decide" : "Decide · \(cards.count)", selected: page == .decide, hot: !cards.isEmpty) { pageRaw = Page.decide.rawValue }
                .keyboardShortcut("2", modifiers: .command)
                .help("One decision at a time (⌘2).")
            PageButton(title: "Daily", selected: page == .daily) { pageRaw = Page.daily.rawValue }
                .keyboardShortcut("3", modifiers: .command)
                .help("Your daily rundown as a newspaper page (⌘3).")
            Spacer(minLength: 12)
            if let run = store.agentRun(.run, "status-sync") {
                AgentStatusPill(run: run)
                Button("Log") { syncLog.on = true }.buttonStyle(QuietButton(color: Theme.info))
            }
            Button(store.agentRun(.run, "status-sync")?.isRunning == true ? "Syncing…" : "Sync now") {
                store.startAgent(.run, taskId: "status-sync", title: "Sync ClickUp statuses", prompt: "Sync my task statuses.")
            }
            .buttonStyle(QuietButton())
            .disabled(store.agentRun(.run, "status-sync")?.isRunning == true)
            .help("Runs the status sync now: ClickUp statuses move forward from git, and the projects update.")
            .sheet(isPresented: $syncLog.on) {
                if let run = store.agentRun(.run, "status-sync") { AgentLogSheet(run: run, close: { syncLog.on = false }) }
            }
            Button(showPanel ? "Hide Claude" : "Claude") { showPanel.toggle() }
                .buttonStyle(QuietButton(color: Theme.accent))
                .keyboardShortcut("j", modifiers: .command)
                .help("Opens a chat with Claude at the side (⌘J).")
        }
        .padding(.horizontal, 24).padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

struct PageButton: View {
    let title: String
    let selected: Bool
    var hot = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: Theme.s(14), weight: .semibold))
                .padding(.horizontal, 16).padding(.vertical, 7)
                .foregroundStyle(selected ? Theme.bg : (hot ? Theme.accent : Theme.muted))
                .background(selected ? Theme.accent : Color.clear, in: Capsule())
                .overlay(Capsule().stroke(selected ? Theme.accent : (hot ? Theme.accent : Theme.line), lineWidth: 1))
                .contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

// MARK: Undo

/// The bar at the bottom of the window while a decision waits out its Undo time.
struct UndoBar: View {
    @EnvironmentObject var store: Store
    var body: some View {
        if let a = store.pending.last {
            TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
                let left = max(0, Int(a.fireAt.timeIntervalSince(ctx.date).rounded(.up)))
                HStack(spacing: 14) {
                    Text(a.label).font(.system(size: Theme.s(13))).lineLimit(2)
                    if store.pending.count > 1 { Text("+\(store.pending.count - 1) more").font(Theme.caption).foregroundStyle(Theme.bg.opacity(0.8)) }
                    Spacer(minLength: 8)
                    Text("\(left)s").font(.system(size: Theme.s(12)).monospacedDigit()).foregroundStyle(Theme.bg.opacity(0.8))
                    Button("Undo") { store.undo(a.id) }
                        .buttonStyle(PrimaryButton(color: Theme.bg.opacity(0.25)))
                        .keyboardShortcut("z", modifiers: .command)
                }
                .foregroundStyle(Theme.bg)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(Theme.ink.opacity(0.92), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: 640)
                .padding(.bottom, 16).padding(.horizontal, 24)
            }
        }
    }
}

// MARK: Home

struct HomeView: View {
    @EnvironmentObject var store: Store
    let tasks: [String: TaskInfo]
    let cards: [DecideCard]
    let select: (String) -> Void
    let decide: () -> Void
    let selected: String

    var body: some View {
        let projects = Projects.build(store, tasks: tasks)
        VStack(alignment: .leading, spacing: 18) {
            NeedsStrip(cards: cards, decide: decide)
            if projects.isEmpty {
                Card { Text("No tasks yet. The status sync fills this list from ClickUp each hour. Use Sync now to run it at once.").foregroundStyle(Theme.muted) }
            }
            ForEach(projects) { p in ProjectCard(project: p, select: select, selected: selected) }
            HStack {
                if let t = store.lastLoad { Text("Updated at \(t.formatted(date: .omitted, time: .shortened)).") }
                Spacer()
                Text("Click a task for its details. ↗ opens it in ClickUp.")
            }
            .font(Theme.caption).foregroundStyle(Theme.muted)
            if !store.snapshot.problems.isEmpty {
                Text("Some files could not be read: " + store.snapshot.problems.joined(separator: "; ")).font(Theme.caption).foregroundStyle(Theme.warn)
            }
        }
    }
}

/// The short list of decisions at the top of the home screen. A click starts the Decide page.
struct NeedsStrip: View {
    @EnvironmentObject var store: Store
    let cards: [DecideCard]
    let decide: () -> Void

    var body: some View {
        if cards.isEmpty {
            HStack {
                Image(systemName: "checkmark.circle").foregroundStyle(Theme.ok)
                Text("Nothing needs you right now.").foregroundStyle(Theme.ok)
                Spacer()
                let running = store.tasks().values.filter { store.state($0).isRunning }.count
                if running > 0 { Text("\(running) agent\(running == 1 ? "" : "s") running").font(Theme.callout).foregroundStyle(Theme.info) }
            }
            .padding(14).background(Theme.sunk, in: RoundedRectangle(cornerRadius: 14))
        } else {
            Button(action: decide) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Needs you · \(cards.count)").font(.system(size: Theme.s(15), weight: .semibold))
                        Spacer()
                        Text("Start deciding →").font(.system(size: Theme.s(13), weight: .semibold))
                    }
                    ForEach(cards.prefix(3)) { c in
                        HStack(spacing: 8) {
                            Text(c.title + ":").foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
                            Text(c.task.name).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(store.breadcrumb(c.task)).font(Theme.caption).foregroundStyle(Theme.muted).lineLimit(1)
                        }.font(Theme.callout)
                    }
                    if cards.count > 3 { Text("and \(cards.count - 3) more").font(Theme.caption).foregroundStyle(Theme.muted) }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.warn.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.warn.opacity(0.5)))
                .contentShape(RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.ink)
        }
    }
}

extension Store {
    /// "Example Platform › P0" for a task in a project; "Other work" otherwise.
    func breadcrumb(_ t: TaskInfo) -> String {
        guard let p = t.projectId, p != t.id else { return "Other work" }
        let all = tasks()
        let pname = Projects.cleanName(all[p]?.name ?? t.work?.projectName ?? p)
        guard let ph = t.phaseId else { return pname }
        let phname = all[ph]?.name ?? t.work?.phaseName ?? ph
        return pname + " › " + (phname.components(separatedBy: " — ").first ?? phname)
    }
}

/// Which projects and phases the user folded or opened. Each key flips its default.
final class Folds {
    static func isOpen(_ key: String, defaultOpen: Bool, in raw: String) -> Bool {
        let flipped = raw.split(separator: ",").map(String.init).contains(key)
        return defaultOpen != flipped
    }
    static func toggle(_ key: String, in raw: inout String) {
        var set = Set(raw.split(separator: ",").map(String.init))
        if set.contains(key) { set.remove(key) } else { set.insert(key) }
        raw = set.sorted().joined(separator: ",")
    }
}

struct ProjectCard: View {
    @EnvironmentObject var store: Store
    let project: ProjectGroup
    let select: (String) -> Void
    let selected: String
    @AppStorage("folds") private var folds = ""
    @StateObject private var notes = Flag()

    var body: some View {
        let all = project.allTasks
        let done = all.filter { store.state($0).isDone }.count
        let needs = all.filter { store.state($0).needsYou }.count
        let open = Folds.isOpen("p-" + project.id, defaultOpen: true, in: folds)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button { Folds.toggle("p-" + project.id, in: &folds) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.down").font(.system(size: Theme.s(11), weight: .semibold))
                            .rotationEffect(.degrees(open ? 0 : -90)).foregroundStyle(Theme.muted)
                        Text(project.name).font(.system(size: Theme.s(16), weight: .semibold)).lineLimit(1)
                        if needs > 0 { Pill(text: "\(needs) need\(needs == 1 ? "s" : "") you", color: Theme.warn) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                Spacer()
                if !project.isOther {
                    Button("Notes") { notes.on = true }.buttonStyle(.plain).font(.system(size: Theme.s(11), weight: .medium)).foregroundStyle(Theme.accent)
                        .help("Notes and standing decisions for the whole project. Agents read them for every task in it.")
                    ShipMenu(projectId: project.id)
                }
                if let u = project.url { ClickUpLink(url: u) }
            }
            if !project.isOther {
                ProgressRow(done: done, total: all.count).padding(.top, 8)
            }
            if open {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(project.phases) { ph in PhaseView(phase: ph, single: project.phases.count == 1, select: select, selected: selected) }
                }.padding(.top, 12)
            }
        }
        .padding(16)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.line))
        .sheet(isPresented: $notes.on) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(project.name + " · project notes").font(.system(size: Theme.s(16), weight: .semibold))
                    Spacer()
                    Button("Done") { notes.on = false }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                }
                ScrollView { NotesView(task: TaskInfo(id: project.id, name: project.name, url: project.url)) }
            }
            .padding(20).frame(minWidth: 560, minHeight: 460)
            .background(Theme.bg).foregroundStyle(Theme.ink).environmentObject(store)
        }
    }
}

/// The project's ship setting: pull requests, or merge with no pull request.
struct ShipMenu: View {
    @EnvironmentObject var store: Store
    let projectId: String
    var body: some View {
        let mode = store.snapshot.settings.projects[projectId]?.ship ?? "pr"
        Menu {
            Button("Pull requests: approve opens a draft PR") { store.setShip(projectId: projectId, "pr") }
            Button("No pull requests: approve merges into the base branch and pushes") { store.setShip(projectId: projectId, "merge") }
        } label: {
            Text(mode == "merge" ? "No PR · merge" : "Pull requests").font(.system(size: Theme.s(11), weight: .medium))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help("How Approve ships the results of this project. A brief's `ship:` line overrides it for one task.")
    }
}

struct ProgressRow: View {
    let done: Int
    let total: Int
    var body: some View {
        HStack(spacing: 10) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.sunk)
                    Capsule().fill(Theme.ok).frame(width: total == 0 ? 0 : g.size.width * CGFloat(done) / CGFloat(total))
                }
            }.frame(height: 7)
            Text("\(done) of \(total) done").font(Theme.caption).foregroundStyle(Theme.muted).fixedSize()
        }
    }
}

struct PhaseView: View {
    @EnvironmentObject var store: Store
    let phase: PhaseGroup
    let single: Bool
    let select: (String) -> Void
    let selected: String
    @AppStorage("folds") private var folds = ""

    var body: some View {
        let done = phase.tasks.filter { store.state($0).isDone }.count
        // A finished phase starts folded, and so do the watching and parked groups.
        let open = single || Folds.isOpen("ph-" + phase.id, defaultOpen: !phase.folded && done < phase.tasks.count, in: folds)
        VStack(alignment: .leading, spacing: 4) {
            if !single {
                Button { Folds.toggle("ph-" + phase.id, in: &folds) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.down").font(.system(size: Theme.s(9), weight: .semibold)).rotationEffect(.degrees(open ? 0 : -90))
                        Text(phase.name).font(.system(size: Theme.s(13), weight: .semibold)).lineLimit(1)
                        Spacer()
                        Text("\(done)/\(phase.tasks.count)").font(Theme.caption).monospacedDigit()
                    }
                    .foregroundStyle(Theme.muted).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if open {
                VStack(spacing: 0) {
                    ForEach(phase.tasks) { t in TaskRow(task: t, selected: selected == t.id, select: { select(t.id) }) }
                }
                .background(Theme.bg.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

/// One task. A click anywhere on the row opens its details. Only the ↗ icon opens ClickUp.
struct TaskRow: View {
    @EnvironmentObject var store: Store
    let task: TaskInfo
    let selected: Bool
    let select: () -> Void

    var body: some View {
        let st = store.state(task)
        HStack(spacing: 10) {
            Button(action: select) {
                HStack(spacing: 10) {
                    StateDot(state: st)
                    Text(task.name).font(.system(size: Theme.s(13), weight: st.needsYou ? .semibold : .regular))
                        .foregroundStyle(st.isDone ? Theme.muted : Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Pill(text: st.label, color: st.color)
                }
                .padding(.vertical, 8).padding(.leading, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let u = task.url { ClickUpLink(url: u).padding(.trailing, 8) } else { Spacer().frame(width: 26) }
        }
        .background(selected ? Theme.accent.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line.opacity(0.6)).frame(height: 0.5).padding(.horizontal, 10) }
    }
}

struct StateDot: View {
    let state: TaskState
    var body: some View {
        let name = state.isDone ? "checkmark.circle.fill" : state.isRunning ? "play.circle" : state.needsYou ? "exclamationmark.circle" : "circle"
        Image(systemName: name).font(.system(size: Theme.s(13))).foregroundStyle(state.color)
    }
}

/// The only control that opens ClickUp.
struct ClickUpLink: View {
    @EnvironmentObject var store: Store
    let url: String
    var body: some View {
        Button { store.open(url) } label: {
            Image(systemName: "arrow.up.right.square").font(.system(size: Theme.s(13))).foregroundStyle(Theme.muted)
        }
        .buttonStyle(.plain)
        .help("Open in ClickUp")
    }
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
                Text("\(qs.count) open question\(qs.count == 1 ? "" : "s"). Answer them on the Decide page, or with Refine.")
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
