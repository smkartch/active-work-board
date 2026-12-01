import SwiftUI

/// The detail panel: one task with its brief, run, result, ship and deploy, its actions, and its note thread.
struct TaskDetail: View {
    @EnvironmentObject var store: Store
    let task: TaskInfo
    let close: () -> Void
    @StateObject private var refine = Flag()
    @StateObject private var log = Flag()

    var body: some View {
        let st = store.state(task)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(store.breadcrumb(task)).font(Theme.caption).foregroundStyle(Theme.muted)
                        Text(task.name).font(.system(size: Theme.s(17), weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if let u = task.url { ClickUpLink(url: u) }
                    Button { close() } label: { Image(systemName: "xmark").foregroundStyle(Theme.muted) }
                        .buttonStyle(.plain).help("Close")
                }
                StageRow(steps: store.steps(task))
                HStack(alignment: .top, spacing: 8) {
                    StateDot(state: st)
                    Text(st.next).font(Theme.callout).fixedSize(horizontal: false, vertical: true)
                }
                actions(st)
                if let r = task.latest {
                    Divider()
                    ResultDetails(row: r, showProposal: false)
                }
                Divider()
                NotesView(task: task)
                if task.results.count > 1 {
                    Divider()
                    section("Earlier runs") {
                        ForEach(task.results.dropFirst()) { r in
                            HStack {
                                Text(r.item.runDate ?? r.id).font(.system(size: Theme.s(11), design: .monospaced))
                                Text(Store.decisionWord(r.state)).font(Theme.caption).foregroundStyle(Theme.muted)
                                Spacer()
                                if let pr = r.item.prUrl { Button("PR") { store.open(pr) }.buttonStyle(QuietButton(color: Theme.muted)) }
                            }
                        }
                    }
                }
            }
            .padding(18)
        }
        .background(Theme.bg)
        .sheet(isPresented: $refine.on) {
            if let run = store.agentRun(.chat, task.id) { RefineSheet(run: run, close: { refine.on = false }).environmentObject(store) }
        }
        .sheet(isPresented: $log.on) {
            if let run = store.agentRun(.run, task.id) ?? store.agentRun(.run, "answers-" + task.id) { AgentLogSheet(run: run, close: { log.on = false }) }
        }
    }

    /// The buttons for the task's state. Decisions on a result are on the Decide page and here.
    @ViewBuilder func actions(_ st: TaskState) -> some View {
        let r = task.latest
        VStack(alignment: .leading, spacing: 10) {
            if let r, r.state == "new" {
                DecisionButtons(row: r, task: task, cardKey: "review-\(r.id)")
            }
            FlowRow {
                if let r, r.state == "approved", store.stage(r) == .shipFailed {
                    Button(Store.retryLabel(r)) { store.reapprove(r) }.buttonStyle(PrimaryButton())
                        .help("Approves the result again, so the shipper tries again.")
                }
                if let r, r.state == "approved", store.stage(r) == .prLinkReady, r.item.prCreated != true, let u = r.item.prUrl {
                    Button("Create pull request") { store.open(u) }.buttonStyle(PrimaryButton())
                }
                if task.brief?.status == "ready", !st.isRunning {
                    Button("Run now") { store.runNow(task.id, title: task.name); log.on = true }.buttonStyle(PrimaryButton(color: Theme.ok))
                        .help("Runs the executor for this task now, in the background.")
                }
                if st.isRunning || store.agentRun(.run, task.id) != nil || store.agentRun(.run, "answers-" + task.id) != nil {
                    Button("Agent log") { log.on = true }.buttonStyle(QuietButton(color: Theme.info))
                }
                if task.brief == nil || task.brief?.status == "draft" {
                    Button(store.agentRun(.chat, task.id)?.isRunning == true ? "Open refine chat" : "Refine") {
                        store.refine(task.id, title: task.name); refine.on = true
                        store.setFocus(.init(kind: "refine", id: task.id, title: task.name, taskId: task.id))
                    }.buttonStyle(QuietButton())
                }
                BriefButton(taskId: task.id)
                Button("Work on it") { store.workOnIt(task) }.buttonStyle(QuietButton())
                    .help("Opens a Claude Code session for this task, in its worktree. The session reports back in the notes.")
                if let r, r.state == "approved", let repo = r.item.repo {
                    GoLiveButton(row: r)
                    DeployButton(repo: repo, taskId: task.id, label: task.name)
                }
                if let r, r.state == "approved", store.stage(r)?.isDone == true {
                    Button("Mark done") { store.decide(r, "done", task: task) }.buttonStyle(QuietButton(color: Theme.ok))
                }
                if let r, r.state != "new" {
                    Menu("More") {
                        if r.state != "on-hold" { Button("Put on hold") { store.decide(r, "on-hold", task: task) } }
                        if r.state != "done" { Button("Mark done") { store.decide(r, "done", task: task) } }
                        Button("Move back to review") { store.decide(r, "new", task: task) }
                    }.menuStyle(.borderlessButton).fixedSize()
                }
            }
            if let r, let f = store.flash[r.id] { Text(f).font(Theme.caption).foregroundStyle(Theme.muted) }
        }
    }

    @ViewBuilder func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle(title)
            c()
        }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: Theme.s(10), weight: .semibold)).kerning(0.9).foregroundStyle(Theme.muted)
    }
}

/// Lays buttons out in rows that wrap.
struct FlowRow<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        FlowLayout(spacing: 8) { content }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height); maxX = max(maxX, x)
        }
        return CGSize(width: min(width, maxX), height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}

/// Brief → Run → Review → Ship → Live.
struct StageRow: View {
    let steps: [(StageStep, StepState)]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                let (fg, bg): (Color, Color) = {
                    switch s.1 {
                    case .done: return (Theme.ok, Theme.ok.opacity(0.14))
                    case .current: return (Theme.bg, Theme.accent)
                    case .todo: return (Theme.muted, Color.clear)
                    case .skipped: return (Theme.muted.opacity(0.6), Color.clear)
                    }
                }()
                Text(s.1 == .skipped ? s.0.rawValue + " –" : s.0.rawValue)
                    .font(.system(size: Theme.s(11), weight: .semibold))
                    .foregroundStyle(fg)
                    .padding(.horizontal, 9).padding(.vertical, 3)
                    .background(bg, in: Capsule())
                    .overlay(Capsule().stroke(s.1 == .todo ? Theme.line : Color.clear))
                if i < steps.count - 1 { Image(systemName: "chevron.right").font(.system(size: Theme.s(8))).foregroundStyle(Theme.muted) }
            }
        }
    }
}

/// The result of a run: summary, reviewer findings, pull request, where the work is, and the proposal.
struct ResultDetails: View {
    @EnvironmentObject var store: Store
    let row: ItemRow
    var showProposal: Bool
    @StateObject private var more = Flag()

    var body: some View {
        let i = row.item
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                if let k = i.kind { Pill(text: k == "proposal" ? "Proposal only" : "Code change", color: Theme.info) }
                if let v = i.verdict { Pill(text: ResultDetails.verdictLabel(v), color: v == "ready" ? Theme.ok : v == "needs-changes" ? Theme.warn : Theme.bad) }
                if let n = i.rounds { Text("\(n) review round\(n == 1 ? "" : "s")").font(Theme.caption).foregroundStyle(Theme.muted) }
                Spacer()
                Text(i.runDate ?? "").font(Theme.caption).foregroundStyle(Theme.muted)
            }
            if let s = i.summary { Text(s).font(Theme.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            let f = i.findings ?? []
            if !f.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionTitle("Reviewer findings")
                    ForEach(Array(f.enumerated()), id: \.offset) { _, x in
                        HStack(alignment: .top, spacing: 8) {
                            Pill(text: x.severity ?? "note", color: x.severity == "high" ? Theme.bad : x.severity == "medium" ? Theme.warn : Theme.info)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(x.location ?? "").font(.system(size: Theme.s(11), design: .monospaced)).foregroundStyle(Theme.muted)
                                Text(x.problem ?? "").font(Theme.callout)
                            }
                        }
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            if let pr = i.prUrl, pr.hasPrefix("https://") {
                HStack(spacing: 8) {
                    Button(i.shipStatus == "pr-link" && i.prCreated != true ? "Create pull request" : "Open pull request") { store.open(pr) }
                        .buttonStyle(QuietButton())
                    Text(ResultDetails.prLabel(pr)).font(.system(size: Theme.s(11), design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            if let n = i.shipNote, !n.isEmpty { Text(n).font(Theme.caption).foregroundStyle(i.shipStatus == "failed" ? Theme.bad : Theme.muted) }
            DisclosureGroup(isExpanded: $more.on) {
                VStack(alignment: .leading, spacing: 6) {
                    copyLine("Branch", i.branch)
                    copyLine("Worktree", i.worktree)
                    copyLine("Proposal", i.proposalPath)
                    if let w = i.worktree, FileManager.default.fileExists(atPath: w) {
                        Button("Show the worktree in Finder") { store.reveal(URL(fileURLWithPath: w)) }.buttonStyle(.plain).font(Theme.caption).foregroundStyle(Theme.accent)
                    }
                    if let p = i.proposal, !p.isEmpty {
                        MarkdownView(markdown: p)
                            .frame(height: 440)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                    }
                }.padding(.top, 6)
            } label: {
                Text(i.proposal?.isEmpty == false ? "Branch, worktree and proposal" : "Branch and worktree").font(Theme.callout).foregroundStyle(Theme.accent)
            }
            .onAppear { if showProposal { more.on = false } }
        }
    }

    @ViewBuilder func copyLine(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(spacing: 8) {
                Text(label).font(Theme.caption).foregroundStyle(Theme.muted).frame(width: 70, alignment: .leading)
                Text(value).font(.system(size: Theme.s(11), design: .monospaced)).textSelection(.enabled).lineLimit(2)
                Button("Copy") { store.copy(value) }.buttonStyle(.plain).font(Theme.caption).foregroundStyle(Theme.accent)
            }
        }
    }

    static func prLabel(_ url: String) -> String {
        guard let c = URLComponents(string: url), let host = c.host else { return url }
        let path = c.path.replacingOccurrences(of: "/pull-requests/new", with: " (new)")
        return host.replacingOccurrences(of: "www.", with: "") + path
    }

    static func verdictLabel(_ v: String) -> String { ["ready": "Reviewer: ready", "needs-changes": "Open findings", "stuck": "Stuck", "failed": "Run failed"][v] ?? v }
}

/// Approve, Needs work, Hold and Reject for a new result, with a note box for the last three.
/// The Approve label says exactly what the shipper will do.
final class DecisionUI: ObservableObject {
    @Published var mode: String? = nil   // "needs-work", "on-hold", "rejected"
    @Published var note = ""
}

struct DecisionButtons: View {
    @EnvironmentObject var store: Store
    let row: ItemRow
    let task: TaskInfo
    let cardKey: String
    var big = false
    /// Plain-letter keys (N, H, R), for the Decide page. They are off while the note box is open.
    var letterKeys = false
    /// Return approves only on a normal review card, never on a stuck or failed run.
    var returnApproves = true
    /// Tells the Decide page when the note box opens or closes, so it can turn its own keys off.
    var noteOpen: (Bool) -> Void = { _ in }
    var onDone: () -> Void = {}
    @StateObject private var ui = DecisionUI()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let mode = ui.mode {
                Text(mode == "needs-work" ? "What must change? The executor reads this note on its next run."
                     : mode == "on-hold" ? "Why on hold? (optional) The agents leave the work alone."
                     : "Why reject it? (optional)")
                    .font(big ? Theme.callout : Theme.caption).foregroundStyle(Theme.muted)
                TextEditor(text: $ui.note)
                    .font(.system(size: Theme.s(big ? 14 : 12)))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: big ? 90 : 60).padding(6)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
                HStack(spacing: 10) {
                    Button(mode == "needs-work" ? "Send to the agent" : mode == "on-hold" ? "Put on hold" : "Reject") {
                        store.decide(row, mode, note: ui.note, task: task, cardKey: cardKey); ui.mode = nil; ui.note = ""; noteOpen(false); onDone()
                    }
                    .buttonStyle(BigButton(primary: true, big: big, color: mode == "rejected" ? Theme.bad : Theme.accent))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(mode == "needs-work" && ui.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Cancel") { ui.mode = nil; noteOpen(false) }.buttonStyle(BigButton(big: big))
                    Text("⌘Return").font(Theme.caption).foregroundStyle(Theme.muted)
                }
            } else {
                let proposal = row.item.kind == "proposal"
                let mode = store.shipMode(task)
                let label = proposal ? "Approve" : mode == "merge" ? "Approve and merge to \(store.baseBranch(task))" : "Approve and open PR"
                FlowRow {
                    Button { store.decide(row, "approved", task: task, cardKey: cardKey); onDone() } label: { KeyLabel(label, key: big && returnApproves ? "Return" : nil) }
                        .buttonStyle(BigButton(primary: returnApproves, big: big, color: Theme.ok))
                        .keyboardShortcut(big && returnApproves ? KeyboardShortcut.defaultAction : nil)
                    Button { ui.mode = "needs-work"; noteOpen(true) } label: { KeyLabel("Needs work", key: letterKeys ? "N" : nil) }
                        .buttonStyle(BigButton(big: big, color: Theme.warn))
                        .keyboardShortcut(letterKeys ? KeyboardShortcut("n", modifiers: []) : nil)
                    Button { ui.mode = "on-hold"; noteOpen(true) } label: { KeyLabel("Hold", key: letterKeys ? "H" : nil) }
                        .buttonStyle(BigButton(big: big, color: Theme.info))
                        .keyboardShortcut(letterKeys ? KeyboardShortcut("h", modifiers: []) : nil)
                    Button { ui.mode = "rejected"; noteOpen(true) } label: { KeyLabel("Reject", key: letterKeys ? "R" : nil) }
                        .buttonStyle(BigButton(big: big, color: Theme.bad))
                        .keyboardShortcut(letterKeys ? KeyboardShortcut("r", modifiers: []) : nil)
                }
                if !proposal {
                    Text(mode == "merge"
                         ? "This project has no pull requests. Approve merges \(row.item.branch ?? "the branch") into \(store.baseBranch(task)) and pushes it."
                         : "Approve pushes \(row.item.branch ?? "the branch") and opens a draft pull request.")
                        .font(Theme.caption).foregroundStyle(Theme.muted)
                }
            }
        }
    }
}

struct KeyLabel: View {
    let text: String
    let key: String?
    init(_ text: String, key: String?) { self.text = text; self.key = key }
    var body: some View {
        HStack(spacing: 8) {
            Text(text)
            if let key {
                Text(key).font(.system(size: Theme.s(10), weight: .medium)).opacity(0.75)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(lineWidth: 0.8).opacity(0.5))
            }
        }
    }
}

/// A button that is large on the Decide page and normal in the detail panel.
struct BigButton: ButtonStyle {
    var primary = false
    var big = false
    var color: Color = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: Theme.s(big ? 15 : 12), weight: .semibold))
            .foregroundStyle(primary ? Theme.bg : color)
            .padding(.horizontal, big ? 20 : 14).padding(.vertical, big ? 11 : 6)
            .background(primary ? color.opacity(configuration.isPressed ? 0.8 : 1) : Color.clear, in: Capsule())
            .overlay(Capsule().stroke(primary ? Color.clear : color.opacity(0.7), lineWidth: 1))
            .contentShape(Capsule())
    }
}

// MARK: Notes

/// The task's note thread: your notes and the agents' replies. Each note shows who read it.
/// The box clears after you send. A standing decision stays on top, and agents keep to it.
struct NotesView: View {
    @EnvironmentObject var store: Store
    let task: TaskInfo
    @StateObject private var box = TextBox()
    @StateObject private var standing = Flag()

    var body: some View {
        let thread = store.snapshot.notes[task.id] ?? []
        let projectNotes = task.projectId.flatMap { store.snapshot.notes[$0] } ?? []
        let decisions = NoteThread.decisions(task: thread, project: projectNotes)
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Notes")
            if !decisions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(decisions) { d in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "pin").font(Theme.caption)
                            Text(d.text).font(Theme.callout).fixedSize(horizontal: false, vertical: true)
                            if d.taskId != task.id { Text("(project)").font(Theme.caption).foregroundStyle(Theme.muted) }
                            Spacer(minLength: 4)
                            Button("End") { store.endDecision(d) }.buttonStyle(.plain).font(Theme.caption).foregroundStyle(Theme.accent)
                                .help("Ends this standing decision. Agents stop keeping to it.")
                        }
                    }
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.warn.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }
            let shown = thread.filter { $0.kind != "read" && $0.kind != "decision" && $0.kind != "end" }
            if shown.isEmpty {
                Text("No notes yet. Agents read your notes on their next run, and reply here.").font(Theme.caption).foregroundStyle(Theme.muted)
            }
            ForEach(shown) { n in NoteBubble(note: n, thread: thread, reader: store.nextReader(task)) }
            HStack(alignment: .bottom, spacing: 8) {
                ChatTextBox(text: $box.text, canSend: true, onSend: send)
                    .frame(minHeight: 36, maxHeight: 110).padding(6)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
                Button("Add") { send() }.buttonStyle(PrimaryButton())
                    .disabled(box.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Toggle("Keep as a standing decision (agents keep to it)", isOn: $standing.on)
                .toggleStyle(.checkbox).font(Theme.caption).foregroundStyle(Theme.muted)
            if let f = store.flash[task.id] { Text(f).font(Theme.caption).foregroundStyle(Theme.bad) }
        }
    }

    func send() {
        store.addNote(taskId: task.id, text: box.text, kind: standing.on ? "decision" : "note")
        box.text = ""; standing.on = false
    }
}

struct NoteBubble: View {
    let note: Note
    let thread: [Note]
    /// The agent that reads the task's notes next, or nil when no agent works on the task now.
    let reader: String?
    var body: some View {
        let readers = NoteThread.readers(of: note, in: thread)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(note.isYou ? "You" : note.author.capitalized).font(.system(size: Theme.s(11), weight: .semibold))
                if let q = note.question { Text("answer to: " + q).font(Theme.caption).foregroundStyle(Theme.muted).lineLimit(1) }
                Spacer()
                Text(NoteBubble.when(note.at)).font(Theme.caption).foregroundStyle(Theme.muted)
            }
            Text(note.text).font(Theme.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if note.isYou {
                if readers.isEmpty {
                    Text(reader.map { "Not read yet. The \($0) read\($0.hasPrefix("agents") ? "" : "s") it next." } ?? "Saved. No agent works on this task now.")
                        .font(Theme.caption).foregroundStyle(Theme.muted)
                } else {
                    Label("Read by " + Set(readers.map { $0.author }).sorted().joined(separator: ", "), systemImage: "checkmark")
                        .font(Theme.caption).foregroundStyle(Theme.ok)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(note.isYou ? Theme.sunk : Theme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .padding(note.isYou ? .trailing : .leading, 24)
    }

    static func when(_ iso: String) -> String {
        guard let d = ISO8601DateFormatter.withFraction.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else { return "" }
        return d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}
