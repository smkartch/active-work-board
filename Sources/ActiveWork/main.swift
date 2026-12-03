import SwiftUI
import AppKit

struct ActiveWorkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = Store()
    @AppStorage(Theme.scaleKey) private var textScale = 1.25

    var body: some Scene {
        WindowGroup("Active Work") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 900, minHeight: 600)
                .preferredColorScheme(.light)
                .onAppear { AppDelegate.store = store; store.start() }
        }
        .defaultSize(width: 1320, height: 920)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Reload") { store.reload() }.keyboardShortcut("r")
                Divider()
                Button("Bigger Text") { textScale = min(2.0, textScale + 0.1) }.keyboardShortcut("=")
                Button("Smaller Text") { textScale = max(0.8, textScale - 0.1) }.keyboardShortcut("-")
                Button("Default Text Size") { textScale = 1.25 }.keyboardShortcut("0")
            }
        }
    }
}

/// `ActiveWork --check` prints what the board would show, then exits. It opens no window.
/// Set ACTIVE_WORK_ROOT to a fixture folder to check the logic without the real board.
@MainActor func runCheck() {
    let store = Store()
    store.reload()
    let tasks = store.tasks()
    print("board: \(store.loader.root.path)")
    for p in Projects.build(store, tasks: tasks) {
        let all = p.allTasks
        let done = all.filter { store.state($0).isDone }.count
        let ship = p.isOther ? "" : " · ship: \(store.snapshot.settings.projects[p.id]?.ship ?? "pr")"
        print("project \(p.name) (\(p.id)) · \(done)/\(all.count) done\(ship)")
        for ph in p.phases {
            print("  phase \(ph.name) · \(ph.tasks.filter { store.state($0).isDone }.count)/\(ph.tasks.count) done")
            for t in ph.tasks {
                let st = store.state(t)
                let steps = store.steps(t).map { "\($0.0.rawValue.prefix(2))\(["done": "+", "current": "*", "todo": "-", "skipped": "/"][String(describing: $0.1)] ?? "?")" }.joined(separator: " ")
                print("    \(t.id) \(t.name) — \(st.label)\(st.needsYou ? " [needs you]" : "") · \(steps)")
            }
        }
    }
    let cards = store.decideCards(tasks: tasks)
    print("decide: \(cards.count)")
    for (i, c) in cards.enumerated() {
        var line = "  \(i + 1). [\(c.kind.rawValue)] \(c.task.name)"
        if let q = c.question { line += " — \(q)" + (c.options.isEmpty ? "" : " {" + c.options.joined(separator: " | ") + "}") }
        if !c.message.isEmpty { line += " — \(c.message)" }
        if c.kind == .review || c.kind == .runFailed { line += " — approve ships by \(c.row?.item.kind == "proposal" ? "none (proposal)" : store.shipMode(c.task)) into \(store.baseBranch(c.task))" }
        print(line)
    }
    let held = store.snapshot.settings.holds
    if !held.isEmpty { print("held: " + held.keys.sorted().joined(separator: ", ")) }
    if !store.snapshot.problems.isEmpty { print("problems: " + store.snapshot.problems.joined(separator: "; ")) }
}

/// `ActiveWork --check-deploy [repo]` checks the private deploy config without changing anything:
/// it finds the tools through the config's shellInit, lists the test targets, and prints the commands a deploy would run.
func runDeployCheck(repo: String?) async {
    guard let c = DeployConfig.load() else { print("No deploy config at \(DeployConfig.url.path), or it does not parse."); return }
    print("config: \(DeployConfig.url.path)")
    print("repo roots: \(c.repoRoots.joined(separator: ", ")) · base: \(c.base) · target pattern: \(c.targetPattern ?? "(none)")")
    let names = (c.checkTools ?? ["git"]).filter { Safe.name($0) }.joined(separator: " ")
    let tools = await Shell.run("for t in \(names); do printf '%s: ' \"$t\"; whence -w \"$t\" || echo MISSING; done", shellInit: c.init_)
    print(tools.out.trimmingCharacters(in: .whitespacesAndNewlines))
    guard let repo else { return }
    let p = await Preflight.run(repo: repo, config: c)
    print("repo: \(p.repoPath) · branch: \(p.branch) · dirty: \(p.dirty) · behind origin: \(p.behind) · last tag: \(p.lastTag ?? "none")")
    print("targets: " + p.targets.map { $0.name }.joined(separator: ", "))
    for problem in p.problems { print("problem: " + problem) }
    let target = c.defaultTargets?[repo] ?? p.targets.first?.name ?? "TARGET"
    if let last = p.lastTag.flatMap(SemVer.init), let steps = DeployPipeline.build(config: c, pre: p, bump: "minor", tag: last.bump("minor"), target: target) {
        print("dry run (minor, \(target)) — nothing runs:")
        for s in steps { print("  [\(s.name)]\(s.noCancel ? " (cannot be stopped)" : "")\n    " + s.command.replacingOccurrences(of: "\n", with: "\n    ")) }
    }
}

/// `ActiveWork --render-markdown <file>` prints the HTML page for a Markdown file, for tests.
if let i = CommandLine.arguments.firstIndex(of: "--render-markdown"), CommandLine.arguments.count > i + 1,
   let md = try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8) {
    print(Markdown.page(Loader.frontMatter(md).1))
    exit(0)
}

/// `ActiveWork --render-daily <file>` prints the newspaper page for a daily edition, for tests.
if let i = CommandLine.arguments.firstIndex(of: "--render-daily"), CommandLine.arguments.count > i + 1,
   let md = try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8) {
    let name = ((CommandLine.arguments[i + 1] as NSString).lastPathComponent as NSString).deletingPathExtension
    print(Daily.page(md, stamp: name, written: Date()))
    exit(0)
}

/// `ActiveWork --print-daily-prompt` prints the prompt that Run daily sends, for tests.
if CommandLine.arguments.contains("--print-daily-prompt") {
    print(Daily.prompt())
    exit(0)
}

/// `ActiveWork --print-golive-guard <command>` prints the guard script, for tests.
if let i = CommandLine.arguments.firstIndex(of: "--print-golive-guard"), CommandLine.arguments.count > i + 1 {
    print(GoLiveGuard.script(command: CommandLine.arguments[i + 1]))
    exit(0)
}

/// `ActiveWork --check-claude` checks that the app can find the claude command and the shell environment.
if CommandLine.arguments.contains("--check-claude") {
    let sem = DispatchSemaphore(value: 0)
    Task {
        if let e = await ClaudeEnv.resolve() {
            print("claude: \(e.path)")
            print("PATH has \((e.env["PATH"] ?? "").split(separator: ":").count) folders; HOME=\(e.env["HOME"] ?? "?")")
        } else { print("claude: NOT FOUND") }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--check-deploy") {
    let repo = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : nil
    let sem = DispatchSemaphore(value: 0)
    Task { await runDeployCheck(repo: repo); sem.signal() }
    sem.wait()
    exit(0)
}

/// `ActiveWork --self-test` runs the write paths (decide with Undo, notes, answers, holds) against ACTIVE_WORK_ROOT.
/// It refuses to run on the real board, because a decision file there is permission to push.
@MainActor func runSelfTest() -> Int32 {
    guard ProcessInfo.processInfo.environment["ACTIVE_WORK_ROOT"] != nil, !Loader.defaultRoot.path.hasSuffix("/.claude/overnight") else {
        print("Set ACTIVE_WORK_ROOT to a copy of fixtures/demo-board. The self-test never runs on the real board."); return 2
    }
    var fails = 0
    func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { fails += 1 } }
    let store = Store()
    store.dryRunAgents = true
    store.reload()
    var cards = store.decideCards()
    // 1. Approve with Undo: nothing is written until the time ends, and Undo drops it.
    guard let review = cards.first(where: { $0.kind == .review }), let row = review.row else { print("FAIL no review card"); return 1 }
    store.decide(row, "approved", task: review.task, cardKey: review.key)
    check(!store.decideCards().contains { $0.key == review.key }, "a pending decision hides its card")
    check(store.loader.readDecisionFile(row.id) == nil, "nothing is written before the Undo time ends")
    store.undo(store.pending[0].id)
    check(store.decideCards().contains { $0.key == review.key }, "Undo brings the card back")
    // 2. Approve and flush: the decision records the ship mode chosen at the click.
    store.decide(row, "approved", note: "Looks good.", task: review.task, cardKey: review.key)
    store.flushPending()
    let d = store.loader.readDecisionFile(row.id)
    check(d?.decision == "approved" && d?.ship == "merge" && d?.base == "master", "approve writes ship=merge, base=master (got \(d?.ship ?? "nil"), \(d?.base ?? "nil"))")
    check(store.snapshot.notes[review.task.id]?.contains { $0.text == "Looks good." && $0.itemId == row.id } == true, "the decision note goes to the thread")
    // 3. A task in a project with pull requests.
    if let l1 = store.tasks()["l1"], let r = l1.latest {
        store.decide(r, "approved", task: l1, cardKey: "x"); store.flushPending()
        check(store.loader.readDecisionFile(r.id)?.ship == "pr", "a task whose brief says ship: pr writes ship=pr")
    }
    // 3b. Open items with no choices: the card splits nothing, and Prepare starts one refiner run for all of them.
    let open = cards.filter { $0.kind == .question && $0.options.isEmpty }
    check(!open.isEmpty && open.allSatisfy { $0.context.isEmpty }, "an item with no choices is an open item, shown whole")
    let chosen = cards.first { $0.kind == .question && !$0.options.isEmpty }
    check(chosen?.question?.hasSuffix("?") == true, "a choice card shows a short question")
    check(store.unpreparedTaskIds(cards) == ["t02"], "the unprepared briefs are found (\(store.unpreparedTaskIds(cards)))")
    store.prepareDecisions(store.unpreparedTaskIds(cards))
    let prep = store.agentRun(.run, Store.prepareRunId)?.lines.first?.text ?? ""
    check(prep.contains("t02") && prep.contains("(options:") && !prep.contains("/.claude/overnight"), "Prepare asks the refiner for choices, on this board")
    store.agentRuns[Store.prepareRunId.isEmpty ? "" : "run-" + Store.prepareRunId] = nil
    check(Store.splitQuestion("Which CI? Bitbucket is in use. We suggest it.") == ("Which CI?", "Bitbucket is in use. We suggest it."), "a question splits from its context")
    // 4. Answer the questions: each answer is a note with its question; the last one starts the refiner (not run here).
    cards = store.decideCards()
    let qs = cards.filter { $0.kind == .question }
    for q in qs { store.answer(q, q.options.first ?? "Use us-east-1.") }
    let before = store.agentRuns.count
    let saved = store.pending; store.pending = []
    for a in saved { a.perform() }
    check(store.decideCards().filter { $0.kind == .question }.isEmpty, "answered questions leave Decide")
    check(store.agentRuns.count == before + 1, "the last answer starts the refiner once")
    check(store.agentRuns.values.first?.lines.first?.text.contains(store.loader.notesDir.lastPathComponent) == true
          && store.agentRuns.values.first?.lines.first?.text.contains("/.claude/overnight") == false, "the refiner prompt points at this board's notes")
    // 5. Hold: the card goes, and the reason becomes a standing decision.
    if let n = store.decideCards().first(where: { $0.kind == .needsMe }) {
        store.hold(n, reason: "Wait for the vendor."); store.flushPending()
        check(!store.decideCards().contains { $0.key == n.key }, "a held card leaves Decide")
        check(store.snapshot.notes[n.task.id]?.contains { $0.kind == "note" && $0.text == "On hold: Wait for the vendor." } == true, "the hold reason is a plain note, not a standing decision")
        // A standing decision can be ended.
        store.addNote(taskId: n.task.id, text: "Use the old API.", kind: "decision")
        let dnote = store.snapshot.notes[n.task.id]?.first { $0.kind == "decision" }
        check(NoteThread.decisions(task: store.snapshot.notes[n.task.id] ?? [], project: []).count == 1, "a standing decision shows")
        if let dnote { store.endDecision(dnote) }
        check(NoteThread.decisions(task: store.snapshot.notes[n.task.id] ?? [], project: []).isEmpty, "End removes the standing decision")
        check(store.decideCards(includeHeld: true).contains { $0.key == n.key }, "the held card is still known")
    }
    // 6. Work only on this Mac: a scratch repo with a bare origin, an unpushed commit, and a result marked done.
    let git = store.loader.root.appendingPathComponent("git-selftest").path
    func sh(_ c: String) { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", c]; p.standardOutput = nil; p.standardError = nil; try? p.run(); p.waitUntilExit() }
    sh("rm -rf '\(git)' && mkdir -p '\(git)' && cd '\(git)' && git init -q --bare -b master origin.git && git clone -q origin.git w && cd w && git checkout -q -b master && echo a > a && git add a && git -c user.name=t -c user.email=t@example.com commit -qm base && git push -q origin master && git checkout -q -b demo/local && echo b > b && git add b && git -c user.name=t -c user.email=t@example.com commit -qm local")
    let wt = git + "/w"
    let item = "2026-12-01-l4"
    let itemJSON = "{\"taskId\":\"l4\",\"taskName\":\"[sdk] Crash on old Android versions\",\"repo\":\"sdk\",\"branch\":\"demo/local\",\"worktree\":\"\(wt)\",\"kind\":\"change\",\"verdict\":\"ready\",\"createdAt\":\"2026-12-01T12:00:00Z\"}"
    try? itemJSON.write(toFile: store.loader.boardDir.path + "/items/\(item).json", atomically: true, encoding: .utf8)
    try? store.loader.writeDecision(itemId: item, decision: "done", note: "")
    store.reload()
    store.refreshLocalWork()
    RunLoop.main.run(until: Date().addingTimeInterval(6))
    let lw = store.localWork[item]
    check(lw?.unpushed == 1 && lw?.dirty == 0, "a done result with an unpushed commit is found (got \(lw.map { "\($0.unpushed) unpushed, \($0.dirty) dirty" } ?? "nothing"))")
    if let card = store.decideCards().first(where: { $0.kind == .localWork }) {
        check(true, "it comes first on Decide: \(store.decideCards().first?.kind == .localWork)")
        sh("cd '\(wt)' && git checkout -q -b other")
        store.pushBranch(card); store.flushPending()
        RunLoop.main.run(until: Date().addingTimeInterval(6))
        check(store.flash[item]?.hasPrefix("Not pushed") == true, "no push when the worktree is on another branch (\(store.flash[item] ?? "-"))")
        sh("cd '\(wt)' && git checkout -q demo/local")
        store.pushBranch(card); store.flushPending()
        RunLoop.main.run(until: Date().addingTimeInterval(8))
        check(store.flash[item] == "Pushed demo/local.", "push of the result's branch (\(store.flash[item] ?? "-"))")
        RunLoop.main.run(until: Date().addingTimeInterval(4))
        check(store.localWork[item]?.unpushed == 0, "after the push, nothing is only on this Mac")
    } else { check(false, "a local-work card shows on Decide") }
    print(fails == 0 ? "all passed" : "\(fails) failed")
    return fails == 0 ? 0 : 1
}

if CommandLine.arguments.contains("--self-test") {
    let code = MainActor.assumeIsolated { runSelfTest() }
    exit(code)
}

if CommandLine.arguments.contains("--check") {
    MainActor.assumeIsolated { runCheck() }
    exit(0)
}
NSApplication.shared.setActivationPolicy(.regular)
ActiveWorkApp.main()
