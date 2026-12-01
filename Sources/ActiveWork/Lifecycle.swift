import Foundation
import SwiftUI

/// Where an approved result is now. The shipper's ship fields go stale once the pull request is merged,
/// so the app also asks git whether the branch is merged, and looks at its own deploys.
enum Stage: Equatable {
    case waitingToShip, shipFailed, prOpen, prLinkReady, merged
    case deployed(tag: String, target: String)
    case liveRequested(tag: String, target: String)

    var label: String {
        switch self {
        case .waitingToShip: return "Waiting to ship"
        case .shipFailed: return "Ship failed"
        case .prOpen: return "Draft PR open"
        case .prLinkReady: return "PR link ready"
        case .merged: return "Merged"
        case .deployed(let tag, let target): return "Deployed \(tag) → \(target)"
        case .liveRequested(let tag, let target): return "Live requested: \(tag) → \(target)"
        }
    }
    var color: Color {
        switch self {
        case .shipFailed: return Theme.bad
        case .merged, .deployed, .liveRequested: return Theme.ok
        default: return Theme.accent
        }
    }
    var isDone: Bool { switch self { case .merged, .deployed, .liveRequested: return true; default: return false } }
}

extension Store {
    /// The latest successful deploy for this result: one that started from its task, or an older one with no task
    /// that started after the user approved the result.
    func deployedJob(for row: ItemRow) -> DeployJob? {
        guard let repo = row.item.repo, let job = jobs[repo], job.state == .succeeded else { return nil }
        if let t = job.taskId { return t == row.item.taskId ? job : nil }
        let approved = row.decision?.decidedAt.flatMap { ISO8601DateFormatter.withFraction.date(from: $0) ?? ISO8601DateFormatter().date(from: $0) }
        return (approved.map { job.startedAt > $0 } ?? false) ? job : nil
    }

    func stage(_ row: ItemRow) -> Stage? {
        guard row.state == "approved" else { return nil }
        if let job = deployedJob(for: row) {
            if let live = goLiveJobs[job.repo], live.state == .succeeded, live.tag == job.tag, live.taskId == nil || live.taskId == row.item.taskId {
                return .liveRequested(tag: live.tag, target: live.target)
            }
            return .deployed(tag: job.tag, target: job.target)
        }
        if merged.contains(row.id) { return .merged }
        switch row.item.shipStatus {
        case "failed": return .shipFailed
        case "pr-open": return .prOpen
        case "pr-link": return .prLinkReady
        case "not-needed", "merged": return .merged
        default: return row.item.kind == "proposal" ? nil : .waitingToShip
        }
    }

    /// The stage of the newest approved result for a task.
    func stage(taskId: String) -> Stage? {
        snapshot.items.filter { $0.item.taskId == taskId && $0.state == "approved" }.compactMap { stage($0) }.first
    }

    /// Asks git which approved results have their branch merged into the base branch on origin.
    /// It reads only; the deploy preflight and the status sync fetch from origin.
    func refreshMerged() {
        let rows = snapshot.items.filter { $0.state == "approved" && $0.item.repo != nil && $0.item.branch != nil }
        let config = deployConfig
        Task { @MainActor in
            var found = Set<String>()
            for r in rows {
                guard let repo = r.item.repo, let branch = r.item.branch, Safe.name(repo),
                      branch.range(of: #"^[A-Za-z0-9._/-]+$"#, options: .regularExpression) != nil else { continue }
                let path = config?.repoPath(repo) ?? {
                    let p = Loader.repoFolder + "/" + repo
                    return FileManager.default.fileExists(atPath: p + "/.git") ? p : nil
                }()
                guard let path else { continue }
                var base = config.map { "origin/" + $0.base } ?? ""
                if base.isEmpty {
                    base = await Shell.run("git symbolic-ref --short refs/remotes/origin/HEAD", cwd: path).out.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard !base.isEmpty else { continue }
                let cmd = """
                    if git rev-parse -q --verify 'refs/heads/\(branch)' >/dev/null; then
                      git merge-base --is-ancestor 'refs/heads/\(branch)' '\(base)' && echo merged
                    else
                      git log '\(base)' -1 --format=%h --grep='\(branch)' | grep -q . && echo merged
                    fi
                    """
                if await Shell.run(cmd, cwd: path, timeout: 20).out.contains("merged") { found.insert(r.id) }
            }
            if found != merged { merged = found }
        }
    }
}

extension ISO8601DateFormatter {
    static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
