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
    /// The project tree from ClickUp, written by task-status-sync. The project is the top task of the parent chain.
    /// The phase is the task just below the project, when the task is two or more levels deep.
    var projectId: String?
    var projectName: String?
    var phaseId: String?
    var phaseName: String?
    var parentId: String?
    /// False for a subtask that is on the board only because its project is the user's.
    var assigned: Bool?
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
    /// For "approved" only: how the user chose to ship, at the time of the click. "pr" (push and open a draft pull request)
    /// or "merge" (merge the branch into `base` and push it, with no pull request). A decision with no `ship` means "pr".
    var ship: String? = nil
    var base: String? = nil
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
    /// Optional fields of the brief's front matter.
    var ship: String? = nil
    var baseBranch: String? = nil
    var repoPath: String? = nil
    /// The first paragraph under "## Goal", for context on Decide cards.
    var goal: String? = nil
    /// False for a brief that is in ready/ but not in queue.md.
    var inQueue = true
}

struct Snapshot {
    var work: [WorkTask] = []
    var items: [ItemRow] = []
    var queue: [QueueRow] = []
    var notes: [String: [Note]] = [:]
    var settings = AppSettings()
    var problems: [String] = []
}

enum Board {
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
