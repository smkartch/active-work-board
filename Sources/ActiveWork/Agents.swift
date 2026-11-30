import Foundation
import SwiftUI

/// Finds the `claude` command and the user's shell environment once. A GUI app does not get the shell's PATH.
enum ClaudeEnv {
    private static var cached: (path: String, env: [String: String])?

    static func resolve() async -> (path: String, env: [String: String])? {
        if let cached { return cached }
        let r = await Shell.run("source ~/.zshrc >/dev/null 2>&1; printf '%s\\0' \"$(command -v claude)\"; env -0", timeout: 30)
        let parts = r.out.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        guard let path = parts.first, path.hasPrefix("/") else { return nil }
        var env: [String: String] = [:]
        for kv in parts.dropFirst() { if let eq = kv.firstIndex(of: "=") { env[String(kv[..<eq])] = String(kv[kv.index(after: eq)...]) } }
        cached = (path, env)
        return cached
    }
}

struct AgentLine: Identifiable, Hashable {
    enum Kind { case you, claude, tool, status, error }
    let id = UUID()
    let kind: Kind
    let text: String
}

/// A Claude Code session that the app runs in the background, with `claude -p` and stream-json.
/// A `run` session gets one prompt and ends. A `chat` session keeps stdin open, so the user can answer in the app.
final class AgentRun: ObservableObject, Identifiable {
    enum Kind: String { case run, chat }
    let id: String
    let taskId: String
    let kind: Kind
    let title: String
    @Published var lines: [AgentLine] = []
    @Published var isRunning = false
    /// True while Claude works on a turn. In a chat, the user can type when it is false.
    @Published var busy = false
    @Published var exitCode: Int32?
    private var proc: StreamingProcess?

    init(taskId: String, kind: Kind, title: String) {
        self.id = "\(kind.rawValue)-\(taskId)"
        self.taskId = taskId; self.kind = kind; self.title = title
    }

    var lastActivity: String { lines.last(where: { $0.kind != .you })?.text ?? "Starting…" }

    @MainActor func start(prompt: String, cwd: String, onEnd: @escaping (AgentRun) -> Void) {
        isRunning = true; busy = true
        lines.append(AgentLine(kind: .you, text: prompt))
        Task { @MainActor in
            guard let env = await ClaudeEnv.resolve() else {
                lines.append(AgentLine(kind: .error, text: "Could not find the claude command in your shell."))
                isRunning = false; busy = false; onEnd(self); return
            }
            var args = ["-p", "--output-format", "stream-json", "--verbose", "--permission-mode", "auto", "--permission-prompts", "none"]
            if kind == .chat { args += ["--input-format", "stream-json"] } else { args.append(prompt) }
            let p = StreamingProcess(executable: env.path, arguments: args, cwd: cwd, environment: env.env)
            p.onLine = { [weak self] l in self?.handle(l) }
            p.onExit = { [weak self] code in
                guard let self else { return }
                self.isRunning = false; self.busy = false; self.exitCode = code
                if code != 0 && !self.lines.contains(where: { $0.kind == .error }) { self.lines.append(AgentLine(kind: .error, text: "Claude ended with exit code \(code).")) }
                onEnd(self)
            }
            proc = p
            do {
                try p.start(keepStdinOpen: kind == .chat)
                if kind == .chat { sendRaw(prompt) }
            } catch {
                lines.append(AgentLine(kind: .error, text: "Could not start Claude: \(error.localizedDescription)"))
                isRunning = false; busy = false; onEnd(self)
            }
        }
    }

    /// Sends the user's next message in a chat.
    func send(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind == .chat, isRunning, !busy, !t.isEmpty else { return }
        lines.append(AgentLine(kind: .you, text: t))
        busy = true
        sendRaw(t)
    }

    private func sendRaw(_ text: String) {
        let msg: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": text]]]]
        if let d = try? JSONSerialization.data(withJSONObject: msg), let s = String(data: d, encoding: .utf8) { proc?.write(s) }
    }

    func stop() {
        if kind == .chat { proc?.closeInput() }
        proc?.terminate()
    }

    private func handle(_ raw: String) {
        guard let d = raw.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            if !raw.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(AgentLine(kind: .status, text: raw)) }
            return
        }
        switch o["type"] as? String {
        case "assistant":
            let content = ((o["message"] as? [String: Any])?["content"] as? [[String: Any]]) ?? []
            for c in content {
                if c["type"] as? String == "text", let t = c["text"] as? String, !t.isEmpty {
                    lines.append(AgentLine(kind: .claude, text: t))
                } else if c["type"] as? String == "tool_use" {
                    lines.append(AgentLine(kind: .tool, text: AgentRun.describe(tool: c["name"] as? String ?? "tool", input: c["input"] as? [String: Any] ?? [:])))
                }
            }
        case "result":
            busy = false
            if o["is_error"] as? Bool == true { lines.append(AgentLine(kind: .error, text: (o["result"] as? String) ?? "The turn ended with an error.")) }
        default:
            break
        }
        if lines.count > 800 { lines.removeFirst(lines.count - 800) }
    }

    static func describe(tool: String, input: [String: Any]) -> String {
        if let d = input["description"] as? String { return "\(tool): \(d)" }
        if let c = input["command"] as? String { return "\(tool): \(c.prefix(120))" }
        if let f = input["file_path"] as? String { return "\(tool): \((f as NSString).lastPathComponent)" }
        if let s = input["skill"] as? String { return "Skill: \(s)" }
        if let p = input["prompt"] as? String { return "\(tool): \(p.prefix(80))" }
        return tool
    }
}

// MARK: Views

struct AgentStatusPill: View {
    @ObservedObject var run: AgentRun
    var body: some View {
        if run.isRunning {
            Pill(text: run.kind == .chat ? "Refine chat open" : "Agent running", color: Theme.info)
        } else if let code = run.exitCode {
            Pill(text: code == 0 ? "Agent finished" : "Agent stopped", color: code == 0 ? Theme.ok : Theme.bad)
        }
    }
}

/// The log or chat of one agent run.
struct AgentTranscript: View {
    @ObservedObject var run: AgentRun
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(run.lines) { l in line(l).id(l.id) }
                    if run.busy {
                        HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Claude is working…").font(.caption).foregroundStyle(Theme.muted) }.id("busy")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .background(Theme.sunk, in: RoundedRectangle(cornerRadius: 10))
            .onChange(of: run.lines.count) { _, _ in if let last = run.lines.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } } }
        }
    }

    @ViewBuilder func line(_ l: AgentLine) -> some View {
        switch l.kind {
        case .you:
            Text(l.text).font(.callout).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8)).textSelection(.enabled)
        case .claude:
            Text((try? AttributedString(markdown: l.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(l.text))
                .font(.callout).textSelection(.enabled)
        case .tool:
            Text("› " + l.text).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(2)
        case .status:
            Text(l.text).font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted).lineLimit(3)
        case .error:
            Text(l.text).font(.callout).foregroundStyle(Theme.bad)
        }
    }
}

/// The log of a Run now session.
struct AgentLogSheet: View {
    @ObservedObject var run: AgentRun
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(run.title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                AgentStatusPill(run: run)
                Spacer()
                if run.isRunning { Button("Stop") { run.stop() }.buttonStyle(QuietButton(color: Theme.bad)) }
                Button("Close") { close() }.buttonStyle(PrimaryButton())
            }
            AgentTranscript(run: run)
            Text("The run keeps going when you close this window. Its result appears in To review.").font(.caption).foregroundStyle(Theme.muted)
            if run.isRunning {
                Text("Stop can leave the task marked “taken” and ~/.claude/overnight/executor.lock in place. To recover, delete the lock and set the brief's status back to ready.")
                    .font(.caption).foregroundStyle(Theme.warn)
            }
        }
        .padding(20).frame(minWidth: 640, idealWidth: 720, minHeight: 480, idealHeight: 620)
        .background(Theme.bg).foregroundStyle(Theme.ink)
    }
}

final class ChatInput: ObservableObject { @Published var text = "" }

/// Refine in the app: the chat with the refiner on the left, the brief on the right. The brief updates as the refiner writes it.
struct RefineSheet: View {
    @EnvironmentObject var store: Store
    @ObservedObject var run: AgentRun
    let close: () -> Void
    @StateObject private var input = ChatInput()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Refine · " + run.title).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                AgentStatusPill(run: run)
                Spacer()
                if run.isRunning { Button("End chat") { run.stop() }.buttonStyle(QuietButton(color: Theme.bad)) }
                Button("Close") { close() }.buttonStyle(PrimaryButton())
            }
            HSplitView {
                VStack(spacing: 8) {
                    AgentTranscript(run: run)
                    HStack(alignment: .bottom, spacing: 8) {
                        TextEditor(text: $input.text)
                            .font(.callout).scrollContentBackground(.hidden)
                            .frame(minHeight: 44, maxHeight: 110).padding(6)
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
                        Button("Send") { run.send(input.text); input.text = "" }
                            .buttonStyle(PrimaryButton())
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(!run.isRunning || run.busy || input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    Text(run.isRunning ? (run.busy ? "Claude is working. You can type your next answer now." : "Press ⌘Return to send.") : "The chat has ended.")
                        .font(.caption).foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minWidth: 380)
                .padding(.trailing, 6)
                BriefPane(taskId: run.taskId).frame(minWidth: 300)
                    .padding(.leading, 6)
            }
        }
        .padding(20).frame(minWidth: 900, idealWidth: 1080, minHeight: 600, idealHeight: 760)
        .background(Theme.bg).foregroundStyle(Theme.ink)
    }
}

/// The brief, read again each time the board reloads (every 5 seconds).
struct BriefPane: View {
    @EnvironmentObject var store: Store
    let taskId: String
    var body: some View {
        let _ = store.lastLoad
        let text = store.loader.briefText(taskId)
        VStack(alignment: .leading, spacing: 6) {
            Text("BRIEF").font(.system(size: 10, weight: .semibold)).kerning(0.9).foregroundStyle(Theme.muted)
            if let text {
                let (front, body) = Loader.frontMatter(text)
                Text([front["status"], front["size"], front["mode"]].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.muted)
                ScrollView {
                    Text((try? AttributedString(markdown: body, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(body))
                        .font(.system(size: 12)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10).background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            } else {
                Text("No brief yet. The refiner writes it as you talk.").font(.callout).foregroundStyle(Theme.muted)
                Spacer()
            }
        }
    }
}
