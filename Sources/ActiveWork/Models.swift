import Foundation

/// One ClickUp task on the board. File: board/work/<taskId>.json. Written by task-status-sync and pickup.
struct WorkTask: Codable, Identifiable, Hashable {
    var taskId: String
    var taskName: String?
    var taskUrl: String?
    var lane: String?
    var clickupStatus: String?
    var note: String?
    var needsMe: String?
    var agent: String?
    var blockedBy: String?
    var updatedAt: String?
    var id: String { taskId }
}

struct Finding: Codable, Hashable {
    var location: String?
    var problem: String?
    var severity: String?
}

/// One result of the executor. File: board/items/<itemId>.json. Written by the executor and ship-approved.
/// The app never writes it.
struct Item: Codable, Hashable {
    var taskId: String?
    var taskName: String?
    var taskUrl: String?
    var repo: String?
    var branch: String?
    var worktree: String?
    var kind: String?
    var verdict: String?
    var rounds: Int?
    var model: String?
    var effort: String?
    var summary: String?
    var findings: [Finding]?
    var proposal: String?
    var proposalPath: String?
    var runDate: String?
    var createdAt: String?
    var shipStatus: String?
    var prUrl: String?
    var shippedAt: String?
    var shipNote: String?
    var prCreated: Bool?
    var rerunOn: String?
}

/// The user's decision on a result. File: board/decisions/<itemId>.json. Written only by this app.
struct Decision: Codable, Hashable {
    var decision: String
    var note: String?
    var decidedAt: String?
}

struct ItemRow: Identifiable, Hashable {
    let id: String
    let item: Item
    let decision: Decision?
    var state: String { decision?.decision ?? "new" }
}

/// One line of queue.md, joined with the front matter of its brief in ready/<taskId>.md.
struct QueueRow: Identifiable, Hashable {
    var id: String { taskId }
    var position: Int?
    var taskId: String
    var taskName: String
    var taskUrl: String?
    var status: String
    var size: String?
    var mode: String?
    var model: String?
    var effort: String?
    var repo: String?
    var openQuestions: [String]
    var parkedInQueue: Bool
}

struct Snapshot {
    var work: [WorkTask] = []
    var items: [ItemRow] = []
    var queue: [QueueRow] = []
    var problems: [String] = []
}

/// A row in "Needs you".
struct Need: Identifiable, Hashable {
    enum Tone { case bad, accent, warn }
    let id: String
    let rank: Int
    let tone: Tone
    let name: String
    let url: String?
    let what: String
    var refineTaskId: String? = nil
    var openUrl: String? = nil
    var goToReview: Bool = false
}

enum Board {
    static let lanes: [(key: String, title: String, sub: String)] = [
        ("active", "Active", "you are working on these"),
        ("blocked", "Blocked", "work stops until something else happens"),
        ("waiting", "Waiting on others", "in review, or code complete and waiting to ship"),
        ("watching", "Watching", "someone else does the work; you keep track"),
        ("parked", "Parked", "on hold or needs refinement; agents skip these"),
    ]

    /// Everything that waits on the user, most urgent first.
    /// `done`: results whose pull request is merged or deployed. Their stale ship links do not need the user.
    static func needs(_ s: Snapshot, done: Set<String> = []) -> [Need] {
        var out: [Need] = []
        for r in s.items {
            let name = r.item.taskName ?? r.item.taskId ?? r.id
            if r.state == "new" {
                let bad = r.item.verdict == "stuck" || r.item.verdict == "failed"
                out.append(Need(id: "review-" + r.id, rank: bad ? 0 : 1, tone: bad ? .bad : .accent, name: name, url: r.item.taskUrl,
                                what: bad ? "The run reports \"\(r.item.verdict ?? "")\". Decide what to do with this result." : "An agent finished this. Review the result.",
                                goToReview: true))
            } else if r.state == "approved" {
                if r.item.shipStatus == "failed" {
                    out.append(Need(id: "ship-" + r.id, rank: 0, tone: .bad, name: name, url: r.item.taskUrl,
                                    what: "The shipper could not push this branch. " + (r.item.shipNote ?? ""), goToReview: true))
                } else if r.item.shipStatus == "pr-link", r.item.prCreated != true, !done.contains(r.id) {
                    out.append(Need(id: "pr-" + r.id, rank: 1, tone: .accent, name: name, url: r.item.taskUrl,
                                    what: "The Bitbucket pull request link is ready. Open it to create the pull request.",
                                    openUrl: r.item.prUrl))
                }
            }
        }
        var named = Set<String>()
        for w in s.work {
            guard let msg = w.needsMe, !msg.isEmpty else { continue }
            named.insert(w.taskId)
            out.append(Need(id: "work-" + w.taskId, rank: 1, tone: .warn, name: w.taskName ?? w.taskId, url: w.taskUrl, what: msg,
                            refineTaskId: msg.hasPrefix("Brief:") ? w.taskId : nil))
        }
        for q in s.queue where q.status == "draft" && !q.parkedInQueue && !named.contains(q.taskId) {
            let first = q.openQuestions.first.map { " " + $0 } ?? ""
            out.append(Need(id: "draft-" + q.taskId, rank: 2, tone: .warn, name: q.taskName, url: q.taskUrl,
                            what: "The brief has open questions." + first, refineTaskId: q.taskId))
        }
        return out.sorted { $0.rank < $1.rank }
    }

    static func running(_ s: Snapshot) -> [QueueRow] { s.queue.filter { $0.status == "taken" } }

    /// Opens a new Claude Code session that asks the executor to run one ready task now.
    static func runURL(taskId: String) -> URL? { sessionURL(prompt: "Run the executor for task \(safeId(taskId)) now.") }

    static func safeId(_ id: String) -> String { id.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }

    static func sessionURL(prompt: String) -> URL? {
        var c = URLComponents()
        c.scheme = "claude"; c.host = "code"; c.path = "/new"
        c.queryItems = [URLQueryItem(name: "q", value: prompt), URLQueryItem(name: "folder", value: Loader.repoFolder)]
        return c.url
    }

    static func refineURL(taskId: String) -> URL? {
        let safe = taskId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        var c = URLComponents()
        c.scheme = "claude"
        c.host = "code"
        c.path = "/new"
        // The Claude app turns a leading "/" in a link into "／", so a link cannot run a command.
        // A plain request starts the refine skill instead. The user still presses Enter.
        c.queryItems = [URLQueryItem(name: "q", value: "Refine task \(safe) for the agent flow."), URLQueryItem(name: "folder", value: Loader.repoFolder)]
        return c.url
    }
}
