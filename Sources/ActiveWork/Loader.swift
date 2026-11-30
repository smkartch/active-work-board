import Foundation

/// Reads the board from ~/.claude/overnight. A file that does not parse (a job may be writing it) keeps its last good value.
final class Loader {
    /// The folder where "Refine in Claude" opens a session. It comes from the line
    /// "- refine folder: ~/code" in ~/.claude/overnight/config.md, which is in no repo.
    /// Without that line, the home folder is used.
    static let repoFolder: String = {
        let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/overnight/config.md")
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.lowercased().hasPrefix("- refine folder:") {
                    let value = line.dropFirst("- refine folder:".count).trimmingCharacters(in: .whitespaces)
                        .trimmingCharacters(in: CharacterSet(charactersIn: "`"))
                    if !value.isEmpty { return (value as NSString).expandingTildeInPath }
                }
            }
        }
        return NSHomeDirectory()
    }()
    let root: URL
    private var workCache: [String: WorkTask] = [:]
    private var itemCache: [String: Item] = [:]
    private var decisionCache: [String: Decision] = [:]

    init(root: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/overnight")) {
        self.root = root
    }

    var boardDir: URL { root.appendingPathComponent("board") }

    func load() -> Snapshot {
        var s = Snapshot()
        let dec = JSONDecoder()

        let work: [String: WorkTask] = readDir("work", cache: &workCache, problems: &s.problems) { try dec.decode(WorkTask.self, from: $0) }
        s.work = work.values.sorted { ($0.taskName ?? $0.taskId).localizedCaseInsensitiveCompare($1.taskName ?? $1.taskId) == .orderedAscending }

        let items: [String: Item] = readDir("items", cache: &itemCache, problems: &s.problems) { try dec.decode(Item.self, from: $0) }
        let decisions: [String: Decision] = readDir("decisions", cache: &decisionCache, problems: &s.problems) { try dec.decode(Decision.self, from: $0) }
        s.items = items.map { ItemRow(id: $0.key, item: $0.value, decision: decisions[$0.key]) }
            .sorted { ($0.item.createdAt ?? "") > ($1.item.createdAt ?? "") }

        s.queue = readQueue()
        return s
    }

    /// Reads every <id>.json in board/<name>/. Files that vanish drop out; files that fail to parse keep the cached value.
    private func readDir<T>(_ name: String, cache: inout [String: T], problems: inout [String], decode: (Data) throws -> T) -> [String: T] {
        let dir = boardDir.appendingPathComponent(name)
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [:] }
        var out: [String: T] = [:]
        for f in files where f.pathExtension == "json" {
            let id = f.deletingPathExtension().lastPathComponent
            if let data = try? Data(contentsOf: f), let v = try? decode(data) {
                out[id] = v
            } else if let old = cache[id] {
                out[id] = old
            } else {
                problems.append("\(name)/\(f.lastPathComponent) does not parse")
            }
        }
        cache = out
        return out
    }

    // MARK: Queue from queue.md and the briefs

    private func readQueue() -> [QueueRow] {
        guard let text = try? String(contentsOf: root.appendingPathComponent("queue.md"), encoding: .utf8) else { return [] }
        var rows: [QueueRow] = []
        var parked = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") { parked = line.lowercased().contains("parked"); continue }
            var pos: Int? = nil
            var rest = ""
            if let m = line.range(of: #"^(\d+)\.\s+"#, options: .regularExpression) {
                pos = Int(line[m].trimmingCharacters(in: CharacterSet(charactersIn: ". ")))
                rest = String(line[m.upperBound...])
            } else if line.hasPrefix("- ") {
                rest = String(line.dropFirst(2))
            } else { continue }
            let parts = rest.components(separatedBy: " — ")
            guard let id = parts.first?.trimmingCharacters(in: .whitespaces), !id.isEmpty, !id.contains(" ") else { continue }
            let name = parts.dropFirst().joined(separator: " — ")
            var row = QueueRow(position: parked ? nil : pos, taskId: id, taskName: name.isEmpty ? id : name, taskUrl: nil,
                               status: parked ? "parked" : "missing", size: nil, mode: nil, model: nil, effort: nil, repo: nil,
                               openQuestions: [], parkedInQueue: parked)
            if let brief = try? String(contentsOf: root.appendingPathComponent("ready/\(id).md"), encoding: .utf8) {
                let (front, body) = Loader.frontMatter(brief)
                if !parked { row.status = front["status"] ?? "draft" }
                row.size = front["size"]; row.mode = front["mode"]; row.model = front["model"]; row.effort = front["effort"]
                row.taskUrl = front["task_url"]
                if let repo = front["repo"] { row.repo = (repo as NSString).lastPathComponent }
                if let n = front["task_name"], !n.isEmpty { row.taskName = n }
                row.openQuestions = Loader.openQuestions(body)
            }
            rows.append(row)
        }
        return rows
    }

    static func frontMatter(_ text: String) -> ([String: String], String) {
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return ([:], text) }
        var out: [String: String] = [:]
        for l in lines[1..<end] {
            guard let c = l.firstIndex(of: ":") else { continue }
            let key = l[..<c].trimmingCharacters(in: .whitespaces)
            var val = String(l[l.index(after: c)...])
            if let hash = val.range(of: " #") { val = String(val[..<hash.lowerBound]) }
            out[key] = val.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return (out, lines[(end + 1)...].joined(separator: "\n"))
    }

    /// The list items under "## Open questions", until the next heading.
    static func openQuestions(_ body: String) -> [String] {
        var inSection = false
        var out: [String] = []
        for raw in body.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") { inSection = line.lowercased().hasPrefix("## open questions"); continue }
            guard inSection else { continue }
            if let m = line.range(of: #"^(-|\*|\d+\.)\s+"#, options: .regularExpression) {
                let q = String(line[m.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !q.isEmpty && q.lowercased() != "none" && q.lowercased() != "none." { out.append(q) }
            }
        }
        return out
    }

    // MARK: Briefs

    /// The brief file ready/<taskId>.md, when it exists.
    func briefURL(_ taskId: String) -> URL? {
        let safe = taskId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !safe.isEmpty else { return nil }
        let url = root.appendingPathComponent("ready/\(safe).md")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func briefText(_ taskId: String) -> String? {
        briefURL(taskId).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    // MARK: Writes (decisions only)

    func writeDecision(itemId: String, decision: String, note: String) throws {
        let dir = boardDir.appendingPathComponent("decisions")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let d = Decision(decision: decision, note: note, decidedAt: iso.string(from: Date()))
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(d).write(to: dir.appendingPathComponent("\(itemId).json"), options: .atomic)
        decisionCache[itemId] = d
    }
}
