import Foundation

/// One entry in a task's note thread. File: board/notes/<task id>/<entry id>.json.
/// Each entry is one file, written once by its author, so the app and the agents never write the same file.
struct Note: Codable, Identifiable, Hashable {
    /// The file name without ".json". It starts with the time, so the names sort in time order.
    var id: String
    var taskId: String
    /// "you" for the user (written only by this app). Agents use their own name: "executor", "refiner", "shipper", "session".
    var author: String
    /// "note": a message. "decision": a standing decision that agents must keep to (for the task, or for every task of a
    /// project when `taskId` is the project). "end": the user ended the decisions in `replyTo`.
    /// "reply": an agent's answer. "read": an agent read the notes in `replyTo`.
    var kind: String
    var text: String
    var at: String
    /// The note IDs that this entry answers or marks as read.
    var replyTo: [String]? = nil
    /// The result that the note is about, when there is one.
    var itemId: String? = nil
    /// The open question of the brief that the note answers.
    var question: String? = nil

    var isYou: Bool { author == "you" }
}

/// The app's own settings, in board/app-settings.json. Only this app writes the file. Agents may read it.
struct AppSettings: Codable, Hashable {
    struct Project: Codable, Hashable { var ship: String? }
    struct Hold: Codable, Hashable { var reason: String; var at: String }
    /// Project task ID → settings. A project with no entry ships with pull requests.
    var projects: [String: Project] = [:]
    /// Decide card key → hold. A held card does not show on the Decide page until its facts change
    /// (the key includes a fingerprint, such as the head commit).
    var holds: [String: Hold] = [:]
}

extension Loader {
    var notesDir: URL { boardDir.appendingPathComponent("notes") }
    var settingsURL: URL { boardDir.appendingPathComponent("app-settings.json") }

    /// Reads every thread in board/notes/. Entries that do not parse are skipped.
    func readNotes() -> [String: [Note]] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: notesDir, includingPropertiesForKeys: nil) else { return [:] }
        let dec = JSONDecoder()
        var out: [String: [Note]] = [:]
        for d in dirs {
            guard let files = try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil) else { continue }
            var notes: [Note] = []
            for f in files where f.pathExtension == "json" {
                guard let data = try? Data(contentsOf: f), let n = try? dec.decode(Note.self, from: data) else { continue }
                notes.append(n)
            }
            notes.sort { (a: Note, b: Note) -> Bool in a.at == b.at ? a.id < b.id : a.at < b.at }
            if !notes.isEmpty { out[d.lastPathComponent] = notes }
        }
        return out
    }

    func readSettings() -> AppSettings {
        guard let data = try? Data(contentsOf: settingsURL), let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }

    func writeSettings(_ s: AppSettings) throws {
        try FileManager.default.createDirectory(at: boardDir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(s).write(to: settingsURL, options: .atomic)
    }

    /// Writes one note from the user. Returns the note.
    @discardableResult
    func writeNote(taskId: String, kind: String = "note", text: String, itemId: String? = nil, question: String? = nil, replyTo: [String]? = nil) throws -> Note {
        let safe = Board.safeId(taskId)
        guard !safe.isEmpty else { throw CocoaError(.fileWriteInvalidFileName) }
        let now = Date()
        let iso = ISO8601DateFormatter.withFraction.string(from: now)
        let stamp = Loader.stamp.string(from: now)
        let id = "\(stamp)-you-\(String(UUID().uuidString.prefix(6)).lowercased())"
        let note = Note(id: id, taskId: safe, author: "you", kind: kind, text: text, at: iso, replyTo: replyTo, itemId: itemId, question: question)
        let dir = notesDir.appendingPathComponent(safe)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(note).write(to: dir.appendingPathComponent(id + ".json"), options: .atomic)
        return note
    }

    static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        return f
    }()
}

/// Helpers for a thread.
enum NoteThread {
    /// The agents that answered or read this note.
    static func readers(of note: Note, in thread: [Note]) -> [Note] {
        thread.filter { !$0.isYou && $0.kind != "end" && ($0.replyTo ?? []).contains(note.id) }
    }

    /// The user's notes that no agent has read yet.
    static func unread(_ thread: [Note]) -> [Note] {
        thread.filter { $0.isYou && $0.kind == "note" && readers(of: $0, in: thread).isEmpty }
    }

    /// Standing decisions for a task: its own, and those of its project.
    static func decisions(task: [Note], project: [Note]) -> [Note] {
        let all = project + task
        let ended = Set(all.filter { $0.isYou && $0.kind == "end" }.flatMap { $0.replyTo ?? [] })
        return all.filter { $0.isYou && $0.kind == "decision" && !ended.contains($0.id) }
    }
}
