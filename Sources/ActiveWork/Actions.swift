import Foundation
import AppKit

/// An action the user took, held for the Undo time before it is written.
/// Nothing leaves the app until the time ends, so Undo never races the shipper. When the app quits, pending actions are written at once.
struct PendingAction: Identifiable {
    let id = UUID()
    /// The Decide card that the action answers. The card stays hidden while the action waits.
    let cardKey: String
    /// What happened, for the Undo bar: "Approved P0.5. It merges into master."
    let label: String
    let fireAt: Date
    let perform: @MainActor () -> Void
}

extension Store {
    static let undoSeconds: TimeInterval = 10

    // MARK: Undo

    func enqueue(_ cardKey: String, _ label: String, _ perform: @escaping @MainActor () -> Void) {
        pending.append(PendingAction(cardKey: cardKey, label: label, fireAt: Date().addingTimeInterval(Store.undoSeconds), perform: perform))
    }

    func undo(_ id: UUID) { pending.removeAll { $0.id == id } }

    func firePending() {
        let now = Date()
        let due = pending.filter { $0.fireAt <= now }
        guard !due.isEmpty else { return }
        pending.removeAll { $0.fireAt <= now }
        for a in due { a.perform() }
    }

    func flushPending() {
        let all = pending
        pending = []
        for a in all { a.perform() }
    }

    // MARK: Decisions

    /// Writes a decision on a result, and the note (when there is one) to the task's thread.
    /// For "approved", `ship` and `base` record what the user chose at the click. The shipper merges only when they say "merge".
    func writeDecision(_ row: ItemRow, _ decision: String, note: String, ship: String? = nil, base: String? = nil) {
        do {
            let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
            try loader.writeDecision(itemId: row.id, decision: decision, note: text, ship: ship, base: base)
            if !text.isEmpty, let t = row.item.taskId { try loader.writeNote(taskId: t, text: text, itemId: row.id) }
            flash[row.id] = decision == "new" ? "Moved back to review." : "Saved."
            reload()
        } catch {
            flash[row.id] = "The decision did not save: \(error.localizedDescription)"
        }
    }

    /// A decision with Undo. `cardKey` hides the card while the decision waits.
    func decide(_ row: ItemRow, _ decision: String, note: String = "", task: TaskInfo? = nil, cardKey: String? = nil) {
        let name = row.item.taskName ?? row.id
        var ship: String? = nil, base: String? = nil
        var label = "\(Store.decisionWord(decision)): \(name)."
        if decision == "approved", let t = task ?? tasks()[row.item.taskId ?? ""] {
            ship = row.item.kind == "proposal" ? "pr" : shipMode(t)
            base = baseBranch(t)
            if row.item.kind != "proposal" {
                label += ship == "merge" ? " The shipper merges it into \(base!) and pushes." : " The shipper opens a draft pull request."
            }
        }
        enqueue(cardKey ?? "decision-\(row.id)", label) { [weak self] in
            self?.writeDecision(row, decision, note: note, ship: ship, base: base)
        }
    }

    /// "Try again" after a failed ship: approves again with the ship mode and base of the first approval,
    /// so a retry never changes a pull request into a merge.
    func reapprove(_ row: ItemRow, cardKey: String? = nil) {
        let ship = row.decision?.ship ?? "pr", base = row.decision?.base
        let what = ship == "merge" ? "The shipper merges it into \(base ?? "the base branch") and pushes." : "The shipper opens a draft pull request."
        enqueue(cardKey ?? "decision-\(row.id)", "Trying again: \(row.item.taskName ?? row.id). " + what) { [weak self] in
            self?.writeDecision(row, "approved", note: "", ship: ship, base: base)
        }
    }

    static func retryLabel(_ row: ItemRow) -> String {
        (row.decision?.ship ?? "pr") == "merge" ? "Try again: merge to \(row.decision?.base ?? "base")" : "Try again: open PR"
    }

    static func decisionWord(_ d: String) -> String {
        ["approved": "Approved", "needs-work": "Needs work", "on-hold": "On hold", "rejected": "Rejected", "done": "Done", "new": "Back to review"][d] ?? d
    }

    // MARK: Notes

    /// Ends a standing decision. The decision note stays (notes never change); an "end" note names it.
    func endDecision(_ note: Note) {
        do { try loader.writeNote(taskId: note.taskId, kind: "end", text: "Ended: " + note.text, replyTo: [note.id]); reload() }
        catch { flash[note.taskId] = "Not saved: \(error.localizedDescription)" }
    }

    func addNote(taskId: String, text: String, kind: String = "note") {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        do { try loader.writeNote(taskId: taskId, kind: kind, text: t); reload() }
        catch { flash[taskId] = "The note did not save: \(error.localizedDescription)" }
    }

    /// Answers one open question of a brief. When the last question has an answer, the refiner updates the brief in the background.
    func answer(_ card: DecideCard, _ answer: String) {
        guard let q = card.question else { return }
        let t = card.task
        let full = t.brief?.openQuestions.first { Store.splitOptions($0).0 == q } ?? q
        enqueue(card.key, "Answered: \(q)") { [weak self] in
            guard let self else { return }
            do { try self.loader.writeNote(taskId: t.id, text: answer, question: full) } catch {
                self.flash[t.id] = "The answer did not save: \(error.localizedDescription)"; return
            }
            self.reload()
            let left = self.decideCards().filter { $0.kind == .question && $0.task.id == t.id }
            if left.isEmpty { self.applyAnswers(t) }
        }
    }

    /// Starts the refiner in the background, to write the user's answers into the brief.
    func applyAnswers(_ t: TaskInfo) {
        let id = Board.safeId(t.id)
        let notes = loader.notesDir.appendingPathComponent(id).path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        startAgent(.run, taskId: "answers-" + id, title: "Apply answers: " + t.name,
                   prompt: "Refine task \(id) for the agent flow. Do not ask me anything: my answers to the brief's open questions are notes in \(notes)/ (the notes with a `question` field). Write each answer into the brief, remove the questions that are answered, and mark those notes as read, as the \"Notes\" section of the board data says. If the brief then passes the clarity rules, set its status to ready.")
    }

    static let prepareRunId = "prepare-decisions"

    /// True while the refiner rewrites open items as decisions.
    var isPreparing: Bool { agentRun(.run, Store.prepareRunId)?.isRunning == true }

    /// Asks the refiner, in the background, to rewrite the open items of these briefs as decisions:
    /// one question each, with context, and 2 to 4 choices with the recommended one first.
    func prepareDecisions(_ taskIds: [String]) {
        let ids = Array(Set(taskIds.map(Board.safeId))).filter { !$0.isEmpty }.sorted()
        guard !ids.isEmpty else { return }
        let home = { (u: URL) in u.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
        let briefs = ids.map { home(loader.root.appendingPathComponent("ready/\($0).md")) }.joined(separator: ", ")
        let prompt = """
        Refine tasks \(ids.joined(separator: ", ")) for the agent flow, without asking me anything. Change only the "## Open questions" section of these briefs: \(briefs).
        I answer each open item in the Active Work app as a card, in a few seconds, with no other context. Rewrite each item so I can decide it from the card alone:
        - One line per item, in this form: `<short question>? <one or two sentences: why it matters, what you found, and what you recommend>. (options: <recommended choice> | <other choice> | ...)`.
        - 2 to 4 choices, each 1 to 5 words, the recommended choice first.
        - An item that says a person must act becomes a choice about who or when, for example "Who sets up the test accounts? ... (options: I do it this week | Ask the platform team | Park the task)".
        - Read the task in ClickUp, the brief, the repo and the notes in \(home(loader.notesDir))/<task id>/ for the facts. Keep to my standing decisions there.
        - Merge items that ask the same thing. Do not answer the items yourself. Do not change any other section, and keep `status: draft`.
        End with one line for each brief: how many items it has now.
        """
        startAgent(.run, taskId: Store.prepareRunId, title: "Prepare decisions", prompt: prompt)
    }

    // MARK: Holds

    func hold(_ card: DecideCard, reason: String) {
        let r = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        enqueue(card.key, "On hold: \(card.task.name).") { [weak self] in
            guard let self else { return }
            var s = self.loader.readSettings()
            s.holds[card.key] = AppSettings.Hold(reason: r.isEmpty ? card.title : r, at: ISO8601DateFormatter.withFraction.string(from: Date()))
            do {
                try self.loader.writeSettings(s)
                if !r.isEmpty { try self.loader.writeNote(taskId: card.task.id, text: "On hold: " + r, itemId: card.row?.id) }
            } catch { self.flash[card.task.id] = "The hold did not save: \(error.localizedDescription)" }
            self.reload()
        }
    }

    /// Hides a card with no other change, for cards that the user handled somewhere else (for example "I created it").
    func dismiss(_ card: DecideCard, _ why: String) {
        enqueue(card.key, why) { [weak self] in
            guard let self else { return }
            var s = self.loader.readSettings()
            s.holds[card.key] = AppSettings.Hold(reason: why, at: ISO8601DateFormatter.withFraction.string(from: Date()))
            try? self.loader.writeSettings(s)
            self.reload()
        }
    }

    func releaseHold(_ key: String) {
        var s = loader.readSettings()
        s.holds[key] = nil
        try? loader.writeSettings(s)
        reload()
    }

    // MARK: Projects

    func setShip(projectId: String, _ mode: String) {
        var s = loader.readSettings()
        s.projects[projectId, default: .init()].ship = mode == "merge" ? "merge" : nil
        do { try loader.writeSettings(s) } catch { flash[projectId] = "The setting did not save: \(error.localizedDescription)" }
        reload()
    }

    // MARK: Work only on this Mac

    /// Asks git which results may hold work that exists only on this Mac: uncommitted files, or commits on no remote.
    func refreshLocalWork() {
        let rows = snapshot.items.filter { r in
            guard let w = r.item.worktree, FileManager.default.fileExists(atPath: w + "/.git") else { return false }
            return ["done", "on-hold", "rejected"].contains(r.state) || (r.state == "approved" && r.item.shipStatus == "failed")
        }
        let jobs = rows.compactMap { r in r.item.worktree.map { (r.id, $0) } }
        Task { @MainActor in
            let found = await Store.scanLocalWork(jobs)
            if found != localWork { localWork = found }
        }
    }

    /// Runs git in each worktree. Not tied to the main actor, so tests can call it.
    nonisolated static func scanLocalWork(_ jobs: [(String, String)]) async -> [String: LocalWork] {
        var found: [String: LocalWork] = [:]
        for (id, w) in jobs {
            let out = await Shell.run("git status --porcelain --untracked-files=no | wc -l; git rev-list --count HEAD --not --remotes; git rev-parse --short HEAD", cwd: w, timeout: 20).out
            // The login shell can print its own lines first, so read the last three.
            let parts = out.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.suffix(3).map { $0 }
            guard parts.count == 3, let dirty = Int(parts[0]), let ahead = Int(parts[1]) else { continue }
            found[id] = LocalWork(path: w, dirty: dirty, unpushed: ahead, head: parts[2])
        }
        return found
    }

    /// Pushes the worktree's branch to origin. Never the base branch, and never with force. The user's click is the approval.
    func pushBranch(_ card: DecideCard) {
        guard let lw = card.local, let row = card.row else { return }
        let base = baseBranch(card.task)
        enqueue(card.key, "Pushing the branch of \(card.task.name).") { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                let out = await Shell.run("git rev-parse --abbrev-ref HEAD", cwd: lw.path).out
                let branch = out.split(whereSeparator: \.isNewline).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                // Push only the result's own branch: never the base branch, never another branch that the worktree moved to.
                guard branch.range(of: #"^[A-Za-z0-9._/-]+$"#, options: .regularExpression) != nil, branch != "HEAD", branch != base,
                      branch == row.item.branch else {
                    self.flash[row.id] = "Not pushed: the worktree is on \(branch.isEmpty ? "no branch" : branch), not \(row.item.branch ?? "the result's branch")."; return
                }
                let r = await Shell.run("git push -u origin '\(branch)'", cwd: lw.path, timeout: 120)
                self.flash[row.id] = r.code == 0 ? "Pushed \(branch)." : "The push failed: " + r.err.trimmingCharacters(in: .whitespacesAndNewlines)
                if r.code == 0 { Notify.post("Pushed \(branch)", card.task.name) }
                self.refreshLocalWork()
            }
        }
    }

    // MARK: Sessions

    /// Opens a new Claude Code session to work on a task with the user. It starts in the task's worktree when there is one.
    /// The session reports back into the task's note thread.
    func workOnIt(_ t: TaskInfo) {
        let id = Board.safeId(t.id)
        let folder = [t.latest?.item.worktree, t.brief?.repoPath].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0) } ?? Loader.repoFolder
        var prompt = "Let's work on ClickUp task \(id) (\(t.name)) together."
        let home = { (u: URL) in u.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }
        if let b = loader.briefURL(id) { prompt += " Read its brief first: \(home(b))." }
        let notes = home(loader.notesDir.appendingPathComponent(id))
        prompt += " Read the notes in \(notes)/ (my standing decisions are the notes with kind \"decision\", also in the project's folder there)."
        prompt += " Ask me before you push, merge, tag or deploy. When we finish a step, write a short reply note in \(notes)/ with author \"session\", as \"Notes\" in \(home(loader.root.appendingPathComponent("README.md"))) says."
        var c = URLComponents()
        c.scheme = "claude"; c.host = "code"; c.path = "/new"
        c.queryItems = [URLQueryItem(name: "q", value: prompt), URLQueryItem(name: "folder", value: folder)]
        if let url = c.url { NSWorkspace.shared.open(url) }
        setFocus(.init(kind: "task", id: t.id, title: t.name, repo: t.repo, branch: t.latest?.item.branch, taskId: t.id))
    }
}
