import Foundation
import SwiftUI
import WebKit

/// The daily rundown, run in the app. Claude runs the `daily` skill and writes the rundown as Markdown to
/// ~/.claude/overnight/board/daily/<date>.md. The app shows the newest file as a newspaper page.
/// Claude writes Markdown, not HTML: the rundown holds ClickUp, commit and doc text, and `Markdown.html`
/// escapes all of it.
enum Daily {
    static var dir: URL {
        // ACTIVE_WORK_ROOT moves it with the rest of the board, for tests.
        Loader.defaultRoot.appendingPathComponent("board/daily")
    }

    static func stamp(_ d: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static func url(for stamp: String) -> URL { dir.appendingPathComponent(stamp + ".md") }

    struct Edition { let stamp: String; let url: URL; let text: String; let written: Date? }

    /// The newest edition, by the date in its file name.
    static func latest() -> Edition? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        let stamps = names.filter { $0.range(of: #"^\d{4}-\d{2}-\d{2}\.md$"#, options: .regularExpression) != nil }
            .map { String($0.dropLast(3)) }.sorted()
        guard let s = stamps.last else { return nil }
        let u = url(for: s)
        guard let text = try? String(contentsOf: u, encoding: .utf8) else { return nil }
        let written = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
        return Edition(stamp: s, url: u, text: text, written: written)
    }

    /// The prompt for the run. It holds no personal details: the skill keeps those.
    static func prompt(date: Date = Date()) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEEE, d MMMM yyyy"
        let path = url(for: stamp(date)).path
        return """
        Run the daily skill for the Active Work app. Today is \(f.string(from: date)).

        This run has no terminal, and nobody can answer a question:
        - Do not ask questions. Skip the hand-off step, and do not start the daily review.
        - Do the gather steps as the skill says. If a source fails, write one line about it, as the skill says.
        - Write the rundown in the skill's layout to this file: \(path)
          Create the folder if it is missing. Write the file once, at the end. Replace a file that is already there.
        - Start the file with this front matter. Put each value on one line, and do not use the # character in a value.
          ---
          headline: <a short newspaper headline for the most important thing today, at most 10 words>
          lede: <one or two sentences that sum up the day>
          since: <the weekday and date of "since">
          codeToReview: <the number of new upstream commits, or 0>
          ---
        - When the file is written, reply with one line: the path of the file.
        """
    }

    /// The newspaper page. Each `### ` heading is one story. The first story is the lead.
    static func page(_ text: String, stamp: String, written: Date?) -> String {
        let (front, body) = Loader.frontMatter(text)
        let esc = Markdown.esc
        var preface: [String] = []
        var stories: [(title: String, body: [String])] = []
        for line in body.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("### ") { stories.append((String(t.dropFirst(4)), [])); continue }
            if stories.isEmpty {
                // The skill's "## Daily — <date>" title line: the masthead shows the date.
                if t.hasPrefix("## ") || t.hasPrefix("# ") { continue }
                preface.append(line)
            } else { stories[stories.count - 1].body.append(line) }
        }

        let dayFmt = DateFormatter(); dayFmt.locale = Locale(identifier: "en_US_POSIX"); dayFmt.dateFormat = "yyyy-MM-dd"
        let longFmt = DateFormatter(); longFmt.locale = Locale(identifier: "en_US_POSIX"); longFmt.dateFormat = "EEEE, MMMM d, yyyy"
        let dateLine = dayFmt.date(from: stamp).map { longFmt.string(from: $0) } ?? stamp
        let timeFmt = DateFormatter(); timeFmt.locale = Locale(identifier: "en_US_POSIX"); timeFmt.dateFormat = "h:mm a"
        var ears: [String] = []
        if let s = front["since"], !s.isEmpty { ears.append("Since " + esc(s)) }
        if let w = written { ears.append("Printed " + esc(timeFmt.string(from: w))) }
        let review = Int(front["codeToReview"] ?? "") ?? 0

        func story(_ s: (title: String, body: [String]), lead: Bool) -> String {
            let kicker = lead ? "<div class=\"kicker\">Lead story</div>" : ""
            // A short lead story stays in one column. Columns only help a long one.
            let cols = lead && s.body.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count > 4
            return "<article class=\"\(lead ? "lead" : "story")\">\(kicker)<h2>\(Markdown.inline(s.title))</h2>" +
                "<div class=\"\(cols ? "copy cols" : "copy")\">\(Markdown.html(s.body.joined(separator: "\n")))</div></article>"
        }

        var html = ""
        let pre = preface.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !pre.isEmpty { html += "<div class=\"preface\">\(Markdown.html(pre))</div>" }
        if let first = stories.first { html += story(first, lead: true) }
        if stories.count > 1 { html += "<div class=\"columns\">" + stories.dropFirst().map { story($0, lead: false) }.joined() + "</div>" }
        if stories.isEmpty && pre.isEmpty { html += "<p class=\"empty\">This edition is empty.</p>" }

        let headline = front["headline"].flatMap { $0.isEmpty ? nil : $0 }
        let lede = front["lede"].flatMap { $0.isEmpty ? nil : $0 }
        let base = Int(Theme.s(11.2))
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root { --paper:#ece6d9; --ink:#2a231c; --muted:#6b6253; --rule:#b9ae9a; --accent:#7a5a40; --ok:#4d6740;
                --serif: "New York", ui-serif, "Iowan Old Style", Georgia, "Times New Roman", serif;
                --sans: -apple-system, "SF Pro Text", "Helvetica Neue", sans-serif; }
        html { background: var(--paper); }
        body { margin: 0; padding: 22px 30px 48px; color: var(--ink); font: \(base)px/1.55 var(--serif); }
        .sheet { max-width: 1180px; margin: 0 auto; }
        .strip { display: flex; justify-content: space-between; gap: 12px; flex-wrap: wrap; font: 600 .78em/1.4 var(--sans);
                 text-transform: uppercase; letter-spacing: .08em; color: var(--muted); padding-bottom: 6px; border-bottom: 1px solid var(--ink); }
        .masthead { text-align: center; margin: 10px 0 4px; font: 700 3.6em/1 var(--serif); letter-spacing: -.01em; }
        .motto { text-align: center; font-style: italic; color: var(--muted); font-size: .95em; margin-bottom: 8px; }
        .dateline { display: flex; justify-content: space-between; gap: 12px; flex-wrap: wrap; border-top: 3px double var(--ink);
                    border-bottom: 1px solid var(--ink); padding: 5px 2px; font: .82em/1.4 var(--sans); letter-spacing: .03em; }
        .dateline b { font-weight: 600; }
        .headline { text-align: center; font: 700 2.4em/1.12 var(--serif); margin: 22px auto 8px; max-width: 26em; }
        .deck { text-align: center; font-style: italic; font-size: 1.18em; color: var(--muted); max-width: 40em; margin: 0 auto 18px; }
        .preface { border-bottom: 1px solid var(--rule); margin-bottom: 14px; }
        article h2 { font: 700 1.3em/1.2 var(--serif); margin: 0 0 .45em; }
        article.lead { border-top: 1px solid var(--ink); border-bottom: 1px solid var(--ink); padding: 12px 0 8px; margin: 6px 0 18px; }
        article.lead h2 { font-size: 1.75em; }
        article.lead .copy.cols { column-width: 22em; column-gap: 2.4em; column-rule: 1px solid var(--rule); }
        .kicker { font: 700 .72em/1 var(--sans); text-transform: uppercase; letter-spacing: .12em; color: var(--accent); margin-bottom: 6px; }
        .columns { column-width: 19em; column-gap: 2.4em; column-rule: 1px solid var(--rule); }
        article.story { break-inside: avoid; padding: 0 0 14px; margin: 0 0 14px; border-bottom: 1px solid var(--rule); display: inline-block; width: 100%; }
        .copy { hyphens: auto; -webkit-hyphens: auto; }
        .copy p { margin: .35em 0 .6em; }
        .copy ul, .copy ol { padding-left: 1.1em; margin: .3em 0 .6em; }
        .copy li { margin: .25em 0; break-inside: avoid; }
        .copy h4 { font: 700 .78em/1.3 var(--sans); text-transform: uppercase; letter-spacing: .08em; color: var(--muted); }
        a { color: var(--ink); text-decoration: underline; text-decoration-color: var(--accent); text-underline-offset: 2px; }
        strong { font-weight: 700; }
        code { font: .86em/1.4 "SF Mono", Menlo, monospace; background: rgba(122,90,64,.1); border-radius: 3px; padding: .05em .3em; }
        pre { white-space: pre-wrap; background: rgba(122,90,64,.08); padding: 8px 10px; border-radius: 4px; }
        pre code { background: none; padding: 0; }
        blockquote { margin: .6em 0; padding: 0 .9em; border-left: 2px solid var(--accent); color: var(--muted); font-style: italic; }
        table { border-collapse: collapse; font-size: .92em; width: 100%; }
        th, td { border-bottom: 1px solid var(--rule); padding: 4px 6px; text-align: left; vertical-align: top; }
        .empty { text-align: center; color: var(--muted); font-style: italic; margin-top: 30px; }
        .colophon { margin-top: 22px; padding-top: 8px; border-top: 3px double var(--ink); text-align: center; font: .78em/1.4 var(--sans); color: var(--muted); }
        </style></head><body><div class="sheet">
        <div class="strip"><span>Active Work</span><span>\(review > 0 ? "\(review) commit\(review == 1 ? "" : "s") wait for review" : "Morning edition")</span></div>
        <div class="masthead">The Daily Rundown</div>
        <div class="motto">All the work that is fit to do</div>
        <div class="dateline"><span><b>\(esc(dateLine))</b></span><span>\(ears.joined(separator: " · "))</span></div>
        \(headline.map { "<h1 class=\"headline\">\(esc($0))</h1>" } ?? "")
        \(lede.map { "<p class=\"deck\">\(esc($0))</p>" } ?? "")
        \(html)
        <div class="colophon">Printed by Claude from ClickUp, your repositories and the Active Work board.</div>
        </div></body></html>
        """
    }
}

/// Shows an HTML page that the app built. Links open in the browser, and JavaScript is off.
struct HTMLPage: NSViewRepresentable {
    let html: String

    func makeCoordinator() -> MarkdownView.Coordinator { MarkdownView.Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let v = WKWebView(frame: .zero, configuration: config)
        v.navigationDelegate = context.coordinator
        v.setValue(false, forKey: "drawsBackground")
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        // Load again only when the page changes, so the 5-second reload keeps the scroll position.
        guard context.coordinator.shown != html else { return }
        context.coordinator.shown = html
        v.loadHTMLString(html, baseURL: nil)
    }
}

/// The Daily tab: a Run daily button and the newest edition as a newspaper page.
struct DailyView: View {
    @EnvironmentObject var store: Store
    @StateObject private var log = Flag()

    var body: some View {
        let _ = store.lastLoad   // read the file again on each board reload
        let edition = Daily.latest()
        let run = store.agentRun(.run, "daily")
        let today = Daily.stamp()
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(edition.map { $0.stamp == today ? "Today's edition" : "Edition of \($0.stamp)" } ?? "No edition yet")
                        .font(.system(size: Theme.s(14), weight: .semibold))
                    if let note = status(edition: edition, run: run, today: today) {
                        Text(note.text).font(Theme.caption).foregroundStyle(note.color)
                    }
                }
                Spacer()
                if let run {
                    AgentStatusPill(run: run)
                    Button("Log") { log.on = true }.buttonStyle(QuietButton(color: Theme.info))
                        .sheet(isPresented: $log.on) {
                            AgentLogSheet(run: run, close: { log.on = false },
                                          footer: "The run keeps going when you close this window. The edition appears in the Daily tab.")
                        }
                }
                if let edition {
                    Button("Open file") { store.openFile(edition.url) }.buttonStyle(QuietButton(color: Theme.muted))
                }
                Button(run?.isRunning == true ? "Printing…" : (edition?.stamp == today ? "Run again" : "Run daily")) {
                    store.runDaily()
                }
                .buttonStyle(PrimaryButton())
                .disabled(run?.isRunning == true)
                .help("Runs your daily skill in the background. It takes a few minutes, and the page updates when it ends.")
            }
            .padding(.horizontal, 24).padding(.vertical, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }

            if let edition {
                HTMLPage(html: Daily.page(edition.text, stamp: edition.stamp, written: edition.written))
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Text("No edition yet.").font(.system(size: Theme.s(16), weight: .semibold))
                    Text("Run daily collects what needs you, where you left off and the code to review, and prints it here as a newspaper page.")
                        .font(Theme.callout).foregroundStyle(Theme.muted).multilineTextAlignment(.center).frame(maxWidth: 420)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    func status(edition: Daily.Edition?, run: AgentRun?, today: String) -> (text: String, color: Color)? {
        if let run, run.isRunning { return ("Printing today's edition. " + run.lastActivity, Theme.info) }
        if let run, let code = run.exitCode {
            if code != 0 { return ("The last run stopped. Open the log to see why.", Theme.bad) }
            if edition?.stamp != today { return ("The run ended, but it wrote no edition for today. Open the log to see why.", Theme.warn) }
        }
        if let edition, edition.stamp != today { return ("This is not today's edition. Click Run daily for today's.", Theme.warn) }
        return nil
    }
}
