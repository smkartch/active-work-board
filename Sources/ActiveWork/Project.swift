import Foundation
import SwiftUI

// MARK: One task, joined from every source

/// One ClickUp task, joined by task ID from the three sources: the task file (work/), the brief (ready/ and queue.md)
/// and the agent results (items/ with decisions/). Every view shows tasks through this type.
struct TaskInfo: Identifiable, Hashable {
    let id: String
    var name: String
    var url: String?
    var work: WorkTask?
    var brief: QueueRow?
    /// The results for this task, newest first.
    var results: [ItemRow] = []
    var latest: ItemRow? { results.first }
    var projectId: String? { work?.projectId }
    var phaseId: String? { work?.phaseId }
    var repo: String? { latest?.item.repo ?? brief?.repo }
}

/// What the app knows about a worktree that may hold work that exists only on this Mac.
struct LocalWork: Hashable {
    var path: String
    var dirty: Int
    /// Commits that are on no remote branch.
    var unpushed: Int
    var head: String
}

// MARK: Where a task is

/// The derived state of a task. Local facts come first (brief, result, decision, git), then ClickUp,
/// because ClickUp statuses are often behind the real work.
struct TaskState: Hashable {
    enum Tone: Hashable { case done, good, accent, warn, bad, quiet, info }
    var label: String
    var tone: Tone
    /// One sentence: the next step, and who takes it.
    var next: String
    var needsYou: Bool = false
    var isDone: Bool = false
    var isRunning: Bool = false

    var color: Color {
        switch tone {
        case .done, .good: return Theme.ok
        case .accent: return Theme.accent
        case .warn: return Theme.warn
        case .bad: return Theme.bad
        case .info: return Theme.info
        case .quiet: return Theme.muted
        }
    }
}

/// The steps that the stage row shows.
enum StageStep: String, CaseIterable { case brief = "Brief", run = "Run", review = "Review", ship = "Ship", live = "Live" }
enum StepState { case done, current, todo, skipped }

extension Store {
    /// All tasks, joined. Project and phase tasks are included; `Projects.build` takes them out of the lists.
    func tasks() -> [String: TaskInfo] {
        let s = snapshot
        var out: [String: TaskInfo] = [:]
        for w in s.work { out[w.taskId] = TaskInfo(id: w.taskId, name: w.taskName ?? w.taskId, url: w.taskUrl, work: w) }
        for q in s.queue {
            var t = out[q.taskId] ?? TaskInfo(id: q.taskId, name: q.taskName, url: q.taskUrl)
            // A task in queue.md and also a finished brief: keep the queue.md row.
            if t.brief == nil || (t.brief?.inQueue == false && q.inQueue) { t.brief = q }
            if t.url == nil { t.url = q.taskUrl }
            out[q.taskId] = t
        }
        for r in s.items {
            guard let id = r.item.taskId else { continue }
            var t = out[id] ?? TaskInfo(id: id, name: r.item.taskName ?? id, url: r.item.taskUrl)
            t.results.append(r)
            out[id] = t
        }
        for (k, v) in out { out[k]?.results = v.results.sorted { ($0.item.createdAt ?? $0.id) > ($1.item.createdAt ?? $1.id) } }
        return out
    }

    /// The agent that reads this task's notes next, or nil when none will. Notes on a finished, held or
    /// rejected task have no reader, and the app says so.
    func nextReader(_ t: TaskInfo) -> String? {
        if let r = t.latest {
            switch r.state {
            case "new", "needs-work": return "executor"
            case "approved" where r.item.shipStatus == nil || r.item.shipStatus == "failed": return "shipper"
            default: break
            }
        }
        switch t.brief?.status {
        case "draft"?: return "refiner"
        case "ready"?, "taken"?: return "executor"
        default: break
        }
        // A project's own thread: every agent that works on a task in the project reads it.
        if t.work?.projectId == t.id || (t.work == nil && t.brief == nil && t.results.isEmpty) { return "agents of this project" }
        return nil
    }

    /// "merge" or "pr": the brief's `ship:` wins, then the project setting. The default is "pr".
    func shipMode(_ t: TaskInfo) -> String {
        if let m = t.brief?.ship?.lowercased(), m == "merge" || m == "pr" { return m }
        if let p = t.projectId, let m = snapshot.settings.projects[p]?.ship { return m }
        return "pr"
    }

    func baseBranch(_ t: TaskInfo) -> String { t.brief?.baseBranch ?? Loader.defaultBase }

    func state(_ t: TaskInfo) -> TaskState {
        var st = baseState(t)
        // A message from the sync or pickup ("Unblocked: …") also puts the task in front of the user.
        if let m = t.work?.needsMe, !m.isEmpty, !st.isDone { st.needsYou = true }
        return st
    }

    private func baseState(_ t: TaskInfo) -> TaskState {
        let running = agentRun(.run, t.id)?.isRunning == true
        if t.brief?.status == "taken" || running {
            return TaskState(label: "Agent running", tone: .info, next: "An agent works on this now. Its result comes to Decide.", isRunning: true)
        }
        if let r = t.latest {
            let mode = shipMode(t)
            switch r.state {
            case "new":
                if r.item.verdict == "stuck" || r.item.verdict == "failed" {
                    return TaskState(label: r.item.verdict == "stuck" ? "Run stuck" : "Run failed", tone: .bad, next: "Decide what to do with this run.", needsYou: true)
                }
                return TaskState(label: "To review", tone: .accent, next: "Review the agent's result.", needsYou: true)
            case "needs-work":
                return TaskState(label: r.item.rerunOn != nil ? "Rework started" : "Rework queued", tone: .info,
                                 next: "The executor reworks this with your note on its next run.")
            case "on-hold":
                return TaskState(label: "On hold", tone: .quiet, next: "On hold. The agents leave it alone until you move it back.")
            case "rejected":
                break   // The task goes back to its brief and ClickUp state.
            case "done":
                return TaskState(label: "Done", tone: .done, next: "Nothing left to do.", isDone: true)
            case "approved":
                if let st = stage(r) {
                    switch st {
                    case .shipFailed:
                        return TaskState(label: "Ship failed", tone: .bad, next: r.item.shipNote ?? "The shipper could not ship this.", needsYou: true)
                    case .prLinkReady where r.item.prCreated != true:
                        return TaskState(label: "Create PR", tone: .accent, next: "Open the link and create the pull request.", needsYou: true)
                    case .waitingToShip:
                        let how = (r.decision?.ship ?? "pr") == "merge" ? "merges it into \(r.decision?.base ?? "the base branch") and pushes" : "pushes it and opens a draft pull request"
                        return TaskState(label: "Waiting to ship", tone: .info, next: "Approved. The shipper \(how) within the hour.")
                    case .prOpen, .prLinkReady:
                        return TaskState(label: "PR open", tone: .accent, next: "Waiting for review and merge of the pull request.")
                    case .merged:
                        return TaskState(label: "Merged", tone: .done, next: mode == "merge" ? "Merged. Deploy it when you are ready." : "Merged. Deploy it, or mark it done.", isDone: true)
                    case .deployed(let tag, let target):
                        return TaskState(label: "Deployed \(tag)", tone: .done, next: "Deployed to \(target). Go live when it is ready.", isDone: true)
                    case .liveRequested(let tag, _):
                        return TaskState(label: "Live requested", tone: .done, next: "Ops deploys \(tag) to live.", isDone: true)
                    }
                }
                return TaskState(label: "Approved", tone: .good, next: "Approved.", isDone: r.item.kind == "proposal")
            default: break
            }
        }
        if let b = t.brief {
            switch b.status {
            case "ready":
                let pos = b.inQueue ? b.position.map { " · #\($0)" } ?? "" : ""
                return TaskState(label: "Ready" + pos, tone: .good, next: "Ready for an agent. Run it now, or the executor takes it.")
            case "draft":
                if !b.openQuestions.isEmpty {
                    let n = b.openQuestions.count
                    return TaskState(label: "Brief: \(n) question\(n == 1 ? "" : "s")", tone: .warn, next: "Answer the brief's open questions.", needsYou: true)
                }
                return TaskState(label: "Brief draft", tone: .warn, next: "Refine the brief until it is ready.")
            case "parked":
                return TaskState(label: "Parked", tone: .quiet, next: "Parked. Agents skip it.")
            case "done" where t.latest == nil:
                return TaskState(label: "Done", tone: .done, next: "Nothing left to do.", isDone: true)
            default: break
            }
        }
        let status = (t.work?.clickupStatus ?? "").lowercased()
        switch t.work?.lane {
        case "done": return TaskState(label: "Done", tone: .done, next: "Nothing left to do.", isDone: true)
        case "blocked": return TaskState(label: "Blocked", tone: .bad, next: t.work?.blockedBy ?? "Waiting on another task.")
        case "watching": return TaskState(label: "Watching", tone: .info, next: "Someone else does this. You keep track.")
        case "parked": return TaskState(label: status == "needs refinement" ? "Needs refinement" : "Parked", tone: .quiet, next: "Refine it to get a brief.")
        default: break
        }
        switch status {
        case "done/live", "closed", "done", "complete": return TaskState(label: "Done", tone: .done, next: "Nothing left to do.", isDone: true)
        case "code complete": return TaskState(label: "Code complete", tone: .good, next: "Waiting to ship or deploy.")
        case "in review": return TaskState(label: "In review", tone: .accent, next: "Waiting for review.")
        case "in progress": return TaskState(label: "In progress", tone: .info, next: "In progress by hand. Refine it for an agent, or work on it.")
        default: return TaskState(label: t.work?.clickupStatus.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "To do", tone: .quiet, next: "Refine it to get a brief, or work on it.")
        }
    }

    /// The stage row: Brief → Run → Review → Ship → Live.
    func steps(_ t: TaskInfo) -> [(StageStep, StepState)] {
        let st = state(t)
        let r = t.latest
        func s(_ step: StageStep) -> StepState {
            switch step {
            case .brief:
                if t.brief == nil { return r == nil ? .current : .skipped }
                return t.brief?.status == "draft" ? .current : .done
            case .run:
                if st.isRunning { return .current }
                if r != nil { return .done }
                return t.brief?.status == "ready" ? .current : .todo
            case .review:
                guard let r else { return .todo }
                return r.state == "new" || r.state == "needs-work" || r.state == "on-hold" ? .current : .done
            case .ship:
                guard let r, r.state == "approved" || r.state == "done" else { return .todo }
                if r.item.kind == "proposal" { return .skipped }
                if r.state == "done" { return .done }
                return (stage(r)?.isDone ?? false) ? .done : .current
            case .live:
                guard let r else { return .todo }
                if case .liveRequested? = stage(r) { return .done }
                if r.state == "done" { return .done }
                if case .deployed? = stage(r) { return .current }
                return st.isDone && t.work?.clickupStatus?.lowercased() == "done/live" ? .done : .todo
            }
        }
        return StageStep.allCases.map { ($0, s($0)) }
    }
}

// MARK: Projects

struct PhaseGroup: Identifiable, Hashable {
    let id: String
    var name: String
    var url: String?
    var tasks: [TaskInfo]
    var folded = false
}

struct ProjectGroup: Identifiable, Hashable {
    static let otherId = "other"
    let id: String
    var name: String
    var url: String?
    var phases: [PhaseGroup]
    var isOther: Bool { id == ProjectGroup.otherId }
    var allTasks: [TaskInfo] { phases.flatMap { $0.tasks } }
}

enum Projects {
    /// Groups the tasks by project, then by phase. Project and phase tasks become headers.
    /// Tasks with no project go in one "Other work" group, split into active, watching and parked.
    @MainActor static func build(_ store: Store, tasks: [String: TaskInfo]) -> [ProjectGroup] {
        // A container is a task that another task names as its project or phase.
        var containers = Set<String>()
        for t in tasks.values {
            if let p = t.projectId, p != t.id { containers.insert(p) }
            if let ph = t.phaseId, ph != t.id { containers.insert(ph) }
        }
        var byProject: [String: [TaskInfo]] = [:]
        var other: [TaskInfo] = []
        for t in tasks.values where !containers.contains(t.id) {
            if let p = t.projectId, p != t.id { byProject[p, default: []].append(t) } else { other.append(t) }
        }
        let sort: ([TaskInfo]) -> [TaskInfo] = { $0.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        var out: [ProjectGroup] = []
        for (pid, list) in byProject {
            let root = tasks[pid]
            let name = root?.name ?? list.first?.work?.projectName ?? pid
            var phases: [String: [TaskInfo]] = [:]
            for t in list { phases[t.phaseId ?? "", default: []].append(t) }
            let groups = phases.map { (phid, ts) -> PhaseGroup in
                if phid.isEmpty { return PhaseGroup(id: pid + "-tasks", name: "Tasks", url: nil, tasks: sort(ts)) }
                let ph = tasks[phid]
                return PhaseGroup(id: phid, name: ph?.name ?? ts.first?.work?.phaseName ?? phid, url: ph?.url, tasks: sort(ts))
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            out.append(ProjectGroup(id: pid, name: cleanName(name), url: root?.url, phases: groups))
        }
        out.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if !other.isEmpty {
            let lane = { (t: TaskInfo) in t.work?.lane ?? "active" }
            let active = other.filter { !["watching", "parked"].contains(lane($0)) }
            var phases = [PhaseGroup(id: "other-active", name: "Your tasks", tasks: sort(active))]
            let watching = other.filter { lane($0) == "watching" }
            let parked = other.filter { lane($0) == "parked" }
            if !watching.isEmpty { phases.append(PhaseGroup(id: "other-watching", name: "Watching", tasks: sort(watching), folded: true)) }
            if !parked.isEmpty { phases.append(PhaseGroup(id: "other-parked", name: "Parked", tasks: sort(parked), folded: true)) }
            out.append(ProjectGroup(id: ProjectGroup.otherId, name: "Other work", url: nil, phases: phases.filter { !$0.tasks.isEmpty }))
        }
        return out
    }

    /// "INITIATIVE - Example Platform" → "Example Platform".
    static func cleanName(_ s: String) -> String {
        s.replacingOccurrences(of: #"^(INITIATIVE|EPIC|PROJECT)\s*[-—:]\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
    }
}

// MARK: Decide cards

/// One decision on the Decide page. `key` includes a fingerprint of the facts, so a held card comes back when they change.
struct DecideCard: Identifiable, Hashable {
    enum Kind: String { case localWork, shipFailed, runFailed, review, createPR, question, refine, needsMe }
    var key: String
    var kind: Kind
    var task: TaskInfo
    var row: ItemRow? = nil
    var question: String? = nil
    /// The open question's full line in the brief. An answer note records this text, so the card does not come back.
    var raw: String? = nil
    /// The sentence or two after the question: why it matters, and the refiner's advice.
    var context: String = ""
    var options: [String] = []
    var message: String = ""
    var local: LocalWork? = nil
    var id: String { key }

    var title: String {
        switch kind {
        case .localWork: return "Work only on this Mac"
        case .shipFailed: return "Ship failed"
        case .runFailed: return "A run needs your call"
        case .review: return "Review a result"
        case .createPR: return "Create a pull request"
        case .question: return options.isEmpty ? "Open item in the brief" : "Make a choice"
        case .refine: return "Finish the brief"
        case .needsMe: return "Needs you"
        }
    }
}

extension Store {
    /// Everything that waits on the user, as Decide cards, in a fixed order. Risk of lost work comes first.
    /// Held cards and cards with a pending (undoable) action are left out.
    func decideCards(tasks: [String: TaskInfo]? = nil, includeHeld: Bool = false) -> [DecideCard] {
        let all = tasks ?? self.tasks()
        var out: [(Int, DecideCard)] = []
        let sorted = all.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for t in sorted {
            for r in t.results {
                if let lw = localWork[r.id], lw.dirty > 0 || lw.unpushed > 0, ["done", "on-hold", "rejected"].contains(r.state) || stage(r) == .shipFailed {
                    out.append((0, DecideCard(key: "local-\(r.id)-\(lw.head)-\(lw.dirty)", kind: .localWork, task: t, row: r, local: lw)))
                }
            }
            guard let r = t.latest else { continue }
            if r.state == "approved", stage(r) == .shipFailed {
                out.append((1, DecideCard(key: "shipfail-\(r.id)-\(r.item.shippedAt ?? "")", kind: .shipFailed, task: t, row: r, message: r.item.shipNote ?? "")))
            } else if r.state == "new", r.item.verdict == "stuck" || r.item.verdict == "failed" {
                out.append((2, DecideCard(key: "run-\(r.id)", kind: .runFailed, task: t, row: r)))
            } else if r.state == "new" {
                out.append((3, DecideCard(key: "review-\(r.id)", kind: .review, task: t, row: r)))
            } else if r.state == "approved", stage(r) == .prLinkReady, r.item.prCreated != true {
                out.append((4, DecideCard(key: "pr-\(r.id)", kind: .createPR, task: t, row: r)))
            }
        }
        for t in sorted {
            if let b = t.brief, b.status == "draft", !b.parkedInQueue, agentRun(.chat, t.id)?.isRunning != true {
                let answered = Set((snapshot.notes[t.id] ?? []).compactMap { $0.question })
                for q in b.openQuestions {
                    let (text, options) = Store.splitOptions(q)
                    let (head, context) = options.isEmpty ? (text, "") : Store.splitQuestion(text)
                    // Older app versions saved only the short question with the answer, so that also counts.
                    if answered.contains(q) || answered.contains(head) { continue }
                    out.append((5, DecideCard(key: "q-\(t.id)-\(Store.hash(q))", kind: .question, task: t, question: head, raw: q, context: context, options: options)))
                }
            }
            // A draft brief with no open question left still needs the user: it must become ready.
            if let b = t.brief, b.status == "draft", !b.parkedInQueue, agentRun(.chat, t.id)?.isRunning != true,
               agentRun(.run, "answers-" + t.id)?.isRunning != true,
               !out.contains(where: { $0.1.kind == .question && $0.1.task.id == t.id }) {
                out.append((5, DecideCard(key: "refine-\(t.id)-\(b.openQuestions.count)", kind: .refine, task: t,
                                          message: b.openQuestions.isEmpty ? "The brief is a draft with no open questions. Read it, and refine it until it is ready."
                                                                           : "You answered the brief's questions. The refiner has not written them in yet.")))
            }
            if let msg = t.work?.needsMe, !msg.isEmpty, !(msg.hasPrefix("Brief:") && t.brief?.status == "draft") {
                out.append((6, DecideCard(key: "needs-\(t.id)-\(Store.hash(msg))", kind: .needsMe, task: t, message: msg)))
            }
        }
        let holds = snapshot.settings.holds
        return out.sorted { $0.0 < $1.0 }.map { $0.1 }
            .filter { includeHeld || holds[$0.key] == nil }
            .filter { !pendingKeys.contains($0.key) }
    }

    /// The tasks whose open items have no choices yet.
    func unpreparedTaskIds(_ cards: [DecideCard]? = nil) -> [String] {
        Array(Set((cards ?? decideCards()).filter { $0.kind == .question && $0.options.isEmpty }.map { $0.task.id })).sorted()
    }

    /// "Use one account or two? (options: One account | Two accounts)" → the question and its options.
    static func splitOptions(_ q: String) -> (String, [String]) {
        guard let m = q.range(of: #"\((options|choices):\s*([^)]*)\)\s*\.?$"#, options: [.regularExpression, .caseInsensitive]) else { return (q, []) }
        let inner = q[m].drop(while: { $0 != ":" }).dropFirst().dropLast(q[m].hasSuffix(".") ? 2 : 1)
        let opts = inner.components(separatedBy: CharacterSet(charactersIn: "|/")).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return (String(q[..<m.lowerBound]).trimmingCharacters(in: .whitespaces), opts)
    }

    /// "Which CI system? Bitbucket is in use. We suggest it." → ("Which CI system?", "Bitbucket is in use. We suggest it.").
    /// A line with no question mark stays whole.
    static func splitQuestion(_ s: String) -> (String, String) {
        guard let q = s.range(of: "? ") else { return (s, "") }
        return (String(s[..<q.lowerBound]) + "?", String(s[q.upperBound...]).trimmingCharacters(in: .whitespaces))
    }

    /// A short, stable hash (FNV-1a), for card keys.
    static func hash(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 36)
    }
}
