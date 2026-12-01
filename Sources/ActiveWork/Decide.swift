import SwiftUI

/// The Decide page's own state: the cards the user skipped this visit (they move to the end), and the open answer box.
final class DecideUI: ObservableObject {
    @Published var skipped: [String] = []
    @Published var typing = false
    @Published var answer = ""
    @Published var showDetails = false
    @Published var holdReason: String? = nil
    /// Every card shown on this visit, for the progress bar.
    @Published var seen: Set<String> = []
}

/// One decision at a time, full window. Return takes the main action. Other keys are on the buttons.
/// → skips (the card comes back at the end), Esc goes back to Projects.
struct DecideView: View {
    @EnvironmentObject var store: Store
    let cards: [DecideCard]
    let leave: () -> Void
    let openTask: (String) -> Void
    @StateObject private var ui = DecideUI()
    @AppStorage("claudePanel") private var showPanel = false

    var ordered: [DecideCard] {
        let skip = ui.skipped
        return cards.filter { !skip.contains($0.key) } + skip.compactMap { k in cards.first { $0.key == k } }
    }

    /// How many cards the user handled on this visit, for the progress bar.
    var done: Int { max(0, ui.seen.count - ordered.count) }

    var body: some View {
        let list = ordered
        VStack(spacing: 0) {
            if let card = list.first {
                HStack(spacing: 12) {
                    Text("Decide · \(list.count) left").font(.system(size: Theme.s(13), weight: .semibold)).foregroundStyle(Theme.muted)
                    Spacer()
                    Button { leave() } label: { KeyLabel("Back to projects", key: "Esc") }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted)
                        .keyboardShortcut(ui.typing || ui.holdReason != nil ? nil : KeyboardShortcut.cancelAction)
                }
                .padding(.horizontal, 32).padding(.top, 18)
                let unprepared = store.unpreparedTaskIds(cards)
                if unprepared.count > 1 || store.isPreparing {
                    HStack(spacing: 10) {
                        Image(systemName: store.isPreparing ? "hourglass" : "wand.and.stars").foregroundStyle(Theme.info)
                        Text(store.isPreparing ? "The refiner is turning open items into choices. Those cards update when it is done."
                             : "\(cards.filter { $0.kind == .question && $0.options.isEmpty }.count) open items in \(unprepared.count) briefs have no choices yet.")
                            .font(Theme.callout)
                        Spacer()
                        if !store.isPreparing {
                            Button("Prepare them all") { store.prepareDecisions(unprepared) }.buttonStyle(QuietButton(color: Theme.info))
                        }
                    }
                    .padding(10).frame(maxWidth: 760)
                    .background(Theme.info.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal, 32).padding(.top, 8)
                }
                ProgressView(value: Double(max(0, done)), total: Double(max(1, done + list.count)))
                    .tint(Theme.accent).frame(maxWidth: 760).padding(.horizontal, 32).padding(.top, 8)
                GeometryReader { geo in
                    ScrollView {
                        CardView(card: card, ui: ui, skip: { skip(card) }, openTask: openTask, talk: { talk(card) })
                            .id(card.key)
                            .frame(maxWidth: 820)
                            .padding(.horizontal, 32).padding(.vertical, 24)
                            .padding(.bottom, 60)
                            // The card sits in the middle of the window; a tall card scrolls.
                            .frame(maxWidth: .infinity, minHeight: geo.size.height)
                    }
                }
                .onChange(of: card.key) { _, _ in ui.typing = false; ui.answer = ""; ui.showDetails = false; ui.holdReason = nil }
                .onChange(of: cards.map { $0.key }, initial: true) { _, keys in ui.seen.formUnion(keys) }
            } else {
                Spacer()
                VStack(spacing: 14) {
                    Image(systemName: "checkmark.circle").font(.system(size: Theme.s(44))).foregroundStyle(Theme.ok)
                    Text("Nothing needs you right now.").font(.system(size: Theme.s(22)))
                    let running = store.tasks().values.filter { store.state($0).isRunning }
                    if !running.isEmpty {
                        Text("\(running.count) agent\(running.count == 1 ? " is" : "s are") working: " + running.map { $0.name }.sorted().joined(separator: ", "))
                            .font(Theme.callout).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    }
                    if !store.pending.isEmpty { Text("Your last choices save when the Undo time ends.").font(Theme.callout).foregroundStyle(Theme.muted) }
                    Button("Back to projects") { leave() }.buttonStyle(BigButton(primary: true, big: true)).keyboardShortcut(.defaultAction)
                }
                .frame(maxWidth: 520)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    func skip(_ c: DecideCard) {
        ui.skipped.removeAll { $0 == c.key }
        ui.skipped.append(c.key)
    }

    func talk(_ c: DecideCard) {
        store.setFocus(.init(kind: c.row != nil ? "result" : "task", id: c.row?.id ?? c.task.id, title: c.task.name,
                             repo: c.task.repo, branch: c.row?.item.branch, taskId: c.task.id))
        showPanel = true
    }
}

/// The card for one decision.
struct CardView: View {
    @EnvironmentObject var store: Store
    let card: DecideCard
    @ObservedObject var ui: DecideUI
    let skip: () -> Void
    let openTask: (String) -> Void
    let talk: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(store.breadcrumb(card.task) + " · " + card.title).font(.system(size: Theme.s(12))).foregroundStyle(Theme.muted)
                HStack(alignment: .firstTextBaseline) {
                    Text(card.task.name).font(.system(size: Theme.s(24), weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if let u = card.task.url { ClickUpLink(url: u) }
                }
            }
            content
            Divider()
            HStack(spacing: 18) {
                Button(action: talk) { KeyLabel("Talk it through with Claude", key: "⌘J") }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                Button { openTask(card.task.id) } label: { Text("Open task details") }.buttonStyle(.plain).foregroundStyle(Theme.accent)
                Spacer()
                Button(action: skip) { KeyLabel("Skip", key: "→") }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                    .keyboardShortcut(ui.typing || ui.holdReason != nil ? nil : KeyboardShortcut(.rightArrow, modifiers: []))
            }
            .font(Theme.callout)
        }
        .padding(28)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line))
        .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
    }

    @ViewBuilder var content: some View {
        switch card.kind {
        case .review, .runFailed:
            if let r = card.row {
                ResultSummary(row: r, big: true)
                DisclosureGroup(isExpanded: $ui.showDetails) {
                    ResultDetails(row: r, showProposal: true).padding(.top, 8)
                } label: { Text("Show findings, branch and proposal").font(Theme.callout).foregroundStyle(Theme.accent) }
                // A stuck or failed run has no Return default: approving it must be a deliberate click.
                DecisionButtons(row: r, task: card.task, cardKey: card.key, big: true, letterKeys: !ui.typing,
                                returnApproves: card.kind == .review, noteOpen: { ui.typing = $0 })
            }
        case .question:
            question
        case .localWork:
            if let lw = card.local, let r = card.row {
                Text(localText(lw, r)).font(.system(size: Theme.s(15))).fixedSize(horizontal: false, vertical: true)
                Text(lw.path).font(.system(size: Theme.s(11), design: .monospaced)).foregroundStyle(Theme.muted).textSelection(.enabled)
                if let f = store.flash[r.id] { Text(f).font(Theme.callout).foregroundStyle(Theme.muted) }
                holdOr {
                    FlowRow {
                        if lw.unpushed > 0 && lw.dirty == 0 {
                            Button { store.pushBranch(card) } label: { KeyLabel("Push \(r.item.branch ?? "the branch")", key: "Return") }
                                .buttonStyle(BigButton(primary: true, big: true)).keyboardShortcut(.defaultAction)
                        }
                        Button { store.workOnIt(card.task) } label: { KeyLabel("Open a session in the worktree", key: lw.unpushed > 0 && lw.dirty == 0 ? "W" : "Return") }
                            .buttonStyle(BigButton(primary: !(lw.unpushed > 0 && lw.dirty == 0), big: true))
                            .keyboardShortcut(lw.unpushed > 0 && lw.dirty == 0 ? KeyboardShortcut("w", modifiers: []) : KeyboardShortcut.defaultAction)
                        holdButton
                    }
                }
            }
        case .shipFailed:
            if let r = card.row {
                Text(card.message.isEmpty ? "The shipper could not ship this result." : card.message)
                    .font(.system(size: Theme.s(15))).foregroundStyle(Theme.bad).fixedSize(horizontal: false, vertical: true)
                holdOr {
                    FlowRow {
                        Button { store.reapprove(r, cardKey: card.key) } label: { KeyLabel(Store.retryLabel(r), key: "Return") }
                            .buttonStyle(BigButton(primary: true, big: true)).keyboardShortcut(.defaultAction)
                        Button { store.workOnIt(card.task) } label: { KeyLabel("Fix it in a session", key: "W") }
                            .buttonStyle(BigButton(big: true)).keyboardShortcut("w", modifiers: [])
                        holdButton
                    }
                }
            }
        case .createPR:
            if let r = card.row {
                Text("The branch is pushed. Bitbucket needs you to create the pull request from the link.").font(.system(size: Theme.s(15)))
                if let n = r.item.shipNote, !n.isEmpty { Text(n).font(Theme.callout).foregroundStyle(Theme.muted) }
                FlowRow {
                    Button { store.open(r.item.prUrl) } label: { KeyLabel("Open the link", key: "Return") }
                        .buttonStyle(BigButton(primary: true, big: true)).keyboardShortcut(.defaultAction)
                    Button { store.dismiss(card, "Pull request created: \(card.task.name).") } label: { KeyLabel("I created it", key: "D") }
                        .buttonStyle(BigButton(big: true, color: Theme.ok)).keyboardShortcut("d", modifiers: [])
                }
            }
        case .refine:
            Text(card.message).font(.system(size: Theme.s(16))).fixedSize(horizontal: false, vertical: true)
            holdOr {
                FlowRow {
                    Button { store.refine(card.task.id, title: card.task.name); openTask(card.task.id) } label: { KeyLabel("Refine it now", key: "Return") }
                        .buttonStyle(BigButton(primary: true, big: true)).keyboardShortcut(.defaultAction)
                    BriefButton(taskId: card.task.id)
                    if card.task.brief?.openQuestions.isEmpty == false {
                        Button { store.applyAnswers(card.task) } label: { KeyLabel("Write my answers in", key: "A") }
                            .buttonStyle(BigButton(big: true)).keyboardShortcut("a", modifiers: [])
                    }
                    holdButton
                }
            }
        case .needsMe:
            Text(card.message).font(.system(size: Theme.s(16))).fixedSize(horizontal: false, vertical: true)
            FlowRow {
                if let u = card.task.url {
                    Button { store.open(u) } label: { KeyLabel("Open in ClickUp", key: "Return") }
                        .buttonStyle(BigButton(primary: true, big: true)).keyboardShortcut(.defaultAction)
                }
                Button { store.dismiss(card, "Noted: \(card.task.name).") } label: { KeyLabel("Got it", key: "D") }
                    .buttonStyle(BigButton(big: true, color: Theme.ok)).keyboardShortcut("d", modifiers: [])
                Button { store.workOnIt(card.task) } label: { KeyLabel("Work on it", key: "W") }
                    .buttonStyle(BigButton(big: true)).keyboardShortcut("w", modifiers: [])
            }
        }
    }

    // MARK: Questions

    @ViewBuilder var question: some View {
        let siblings = card.task.brief?.openQuestions.count ?? 1
        if card.options.isEmpty {
            // Not a decision yet: the item is a note from the brief. Show it as context, and offer to turn it into a choice.
            VStack(alignment: .leading, spacing: 6) {
                Text("The brief says").font(Theme.caption).foregroundStyle(Theme.muted)
                Text(card.question ?? "").font(.system(size: Theme.s(16))).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.warn.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        } else {
            Text(card.question ?? "").font(.system(size: Theme.s(20), weight: .medium)).fixedSize(horizontal: false, vertical: true)
            if !card.context.isEmpty { Text(card.context).font(.system(size: Theme.s(14))).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true) }
        }
        TaskContext(task: card.task)
        if siblings > 1 { Text("This brief has \(siblings) open items. Each one is its own card.").font(Theme.caption).foregroundStyle(Theme.muted) }
        if card.options.isEmpty && !ui.typing {
            if store.isPreparing {
                Label("The refiner is turning the open items into choices. This card comes back with buttons when it is done.", systemImage: "hourglass")
                    .font(Theme.callout).foregroundStyle(Theme.info)
            }
            holdOr {
                FlowRow {
                    Button { store.prepareDecisions(store.unpreparedTaskIds()) } label: { KeyLabel("Turn this into a choice", key: "Return") }
                        .buttonStyle(BigButton(primary: true, big: true)).keyboardShortcut(.defaultAction)
                        .disabled(store.isPreparing)
                        .help("The refiner reads the task, the code and the notes, then writes a short question with 2 to 4 choices. It does this for every open item with no choices.")
                    Button { ui.typing = true } label: { KeyLabel("Type an answer", key: "T") }
                        .buttonStyle(BigButton(big: true)).keyboardShortcut("t", modifiers: [])
                    Button { store.workOnIt(card.task) } label: { KeyLabel("Do it myself", key: "W") }
                        .buttonStyle(BigButton(big: true)).keyboardShortcut("w", modifiers: [])
                    holdButton
                }
            }
        } else if ui.typing {
            TextEditor(text: $ui.answer)
                .font(.system(size: Theme.s(15)))
                .scrollContentBackground(.hidden)
                .frame(minHeight: 70, maxHeight: 160).padding(8)
                .background(Theme.bg, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
                .onAppear { ui.typing = true }
            HStack(spacing: 10) {
                Button { store.answer(card, ui.answer) } label: { KeyLabel("Send answer", key: "⌘Return") }
                    .buttonStyle(BigButton(primary: true, big: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(ui.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button(card.options.isEmpty ? "Back" : "Back to the choices") { ui.typing = false }.buttonStyle(BigButton(big: true))
                Button { store.refine(card.task.id, title: card.task.name); openTask(card.task.id) } label: { Text("Discuss it with the refiner") }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent)
            }
            Text("When every item has an answer, the refiner updates the brief in the background.").font(Theme.caption).foregroundStyle(Theme.muted)
        } else {
            FlowRow {
                ForEach(Array(card.options.prefix(9).enumerated()), id: \.offset) { i, o in
                    Button { store.answer(card, o) } label: { KeyLabel(o, key: "\(i + 1)") }
                        .buttonStyle(BigButton(primary: i == 0, big: true))
                        .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [])
                }
                Button { ui.typing = true } label: { KeyLabel("Type an answer", key: "T") }
                    .buttonStyle(BigButton(big: true)).keyboardShortcut("t", modifiers: [])
            }
        }
    }

    // MARK: Hold

    var holdButton: some View {
        Button { ui.holdReason = "" } label: { KeyLabel("Hold", key: "H") }
            .buttonStyle(BigButton(big: true, color: Theme.info)).keyboardShortcut("h", modifiers: [])
    }

    /// Shows the hold reason box in place of the buttons while it is open.
    @ViewBuilder func holdOr<C: View>(@ViewBuilder _ buttons: () -> C) -> some View {
        if let reason = ui.holdReason {
            Text("Why hold it? The card comes back when the work changes. The reason goes into the task's notes as a standing decision.")
                .font(Theme.callout).foregroundStyle(Theme.muted)
            TextField("For example: keep this local until the spike is done", text: Binding(get: { reason }, set: { ui.holdReason = $0 }))
                .textFieldStyle(.roundedBorder).font(.system(size: Theme.s(14)))
                .onSubmit { store.hold(card, reason: ui.holdReason ?? ""); ui.holdReason = nil }
            HStack {
                Button("Hold") { store.hold(card, reason: ui.holdReason ?? ""); ui.holdReason = nil }
                    .buttonStyle(BigButton(primary: true, big: true, color: Theme.info))
                Button("Cancel") { ui.holdReason = nil }.buttonStyle(BigButton(big: true)).keyboardShortcut(.cancelAction)
            }
        } else {
            buttons()
        }
    }

    func localText(_ lw: LocalWork, _ r: ItemRow) -> String {
        var parts: [String] = []
        if lw.unpushed > 0 { parts.append("\(lw.unpushed) commit\(lw.unpushed == 1 ? "" : "s") on no remote") }
        if lw.dirty > 0 { parts.append("\(lw.dirty) changed file\(lw.dirty == 1 ? "" : "s") not committed") }
        let state = Store.decisionWord(r.state).lowercased()
        return "This result is marked \(state), but its worktree has " + parts.joined(separator: " and ") + ". If the worktree goes, this work is lost."
    }
}

/// What the task is about, from its brief, so a card makes sense without other context.
struct TaskContext: View {
    let task: TaskInfo
    var body: some View {
        if let goal = task.brief?.goal {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("About this task").font(Theme.caption).foregroundStyle(Theme.muted)
                    if let size = task.brief?.size { Text(size).font(Theme.caption).foregroundStyle(Theme.muted) }
                    Spacer()
                    BriefButton(taskId: task.id)
                }
                Text(goal).font(.system(size: Theme.s(13))).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.bg.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

/// The short view of a result for a card: verdict, findings count, and summary.
struct ResultSummary: View {
    let row: ItemRow
    var big = false
    var body: some View {
        let i = row.item
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let v = i.verdict { Pill(text: ResultDetails.verdictLabel(v), color: v == "ready" ? Theme.ok : v == "needs-changes" ? Theme.warn : Theme.bad) }
                Pill(text: "\((i.findings ?? []).count) findings", color: Theme.info)
                if let n = i.rounds { Pill(text: "\(n) round\(n == 1 ? "" : "s")", color: Theme.info) }
                if i.kind == "proposal" { Pill(text: "Proposal only", color: Theme.info) }
            }
            if let s = i.summary {
                Text(s).font(.system(size: Theme.s(big ? 15 : 12))).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
