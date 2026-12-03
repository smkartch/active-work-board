import Foundation
import SwiftUI
import WebKit

/// A small Markdown to HTML converter for proposals and briefs: headings, paragraphs, lists (also nested and
/// task lists), block quotes, fenced code, tables, rules, and inline bold, italic, code and links.
/// All text is HTML-escaped first, so nothing in a file can add markup or script.
enum Markdown {
    static func html(_ md: String) -> String {
        var out: [String] = []
        let lines = md.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        var para: [String] = []
        var listStack: [(kind: String, indent: Int)] = []

        func flushPara() {
            if !para.isEmpty { out.append("<p>" + inline(para.joined(separator: " ")) + "</p>"); para = [] }
        }
        func closeLists(to level: Int = 0) {
            while listStack.count > level { out.append("</li></\(listStack.removeLast().kind)>") }
        }

        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)
            let indent = raw.prefix { $0 == " " }.count + raw.prefix { $0 == "\t" }.count * 4

            // Fenced code
            if line.hasPrefix("```") {
                flushPara(); closeLists()
                let lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") { code.append(lines[i]); i += 1 }
                out.append("<pre><code\(lang.isEmpty ? "" : " class=\"lang-\(esc(lang))\"")>" + esc(code.joined(separator: "\n")) + "</code></pre>")
                i += 1; continue
            }
            // Blank line
            if line.isEmpty { flushPara(); if !(nextIsListItem(lines, i + 1)) { closeLists() }; i += 1; continue }
            // Heading
            if let m = line.range(of: #"^#{1,6} "#, options: .regularExpression) {
                flushPara(); closeLists()
                let level = line[m].filter { $0 == "#" }.count
                out.append("<h\(level)>" + inline(String(line[m.upperBound...])) + "</h\(level)>")
                i += 1; continue
            }
            // Rule
            if line.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil {
                flushPara(); closeLists(); out.append("<hr>"); i += 1; continue
            }
            // Table: a header row, then a separator row
            if line.hasPrefix("|"), i + 1 < lines.count,
               lines[i + 1].trimmingCharacters(in: .whitespaces).range(of: #"^\|?\s*:?-{3,}"#, options: .regularExpression) != nil {
                flushPara(); closeLists()
                var rows: [[String]] = [cells(line)]
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") { rows.append(cells(lines[i])); i += 1 }
                var t = "<div class=\"table\"><table><thead><tr>" + rows[0].map { "<th>" + inline($0) + "</th>" }.joined() + "</tr></thead><tbody>"
                for r in rows.dropFirst() { t += "<tr>" + r.map { "<td>" + inline($0) + "</td>" }.joined() + "</tr>" }
                out.append(t + "</tbody></table></div>")
                continue
            }
            // Block quote
            if line.hasPrefix(">") {
                flushPara(); closeLists()
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    q.append(String(lines[i].trimmingCharacters(in: .whitespaces).dropFirst()).trimmingCharacters(in: .whitespaces)); i += 1
                }
                out.append("<blockquote>" + html(q.joined(separator: "\n")) + "</blockquote>")
                continue
            }
            // List item
            if let m = line.range(of: #"^([-*+]|\d+[.)])\s+"#, options: .regularExpression) {
                flushPara()
                let kind = line[m].first!.isNumber ? "ol" : "ul"
                let level = indent / 2
                if listStack.isEmpty || level > (listStack.last!.indent) && listStack.count <= level {
                    out.append("<\(kind)>"); listStack.append((kind, level))
                } else {
                    while listStack.count > 1, level < listStack.last!.indent { out.append("</li></\(listStack.removeLast().kind)>") }
                    if listStack.last!.kind != kind { out.append("</li></\(listStack.removeLast().kind)><\(kind)>"); listStack.append((kind, level)) }
                    else { out.append("</li>") }
                }
                var text = String(line[m.upperBound...])
                var cls = ""
                if let box = text.range(of: #"^\[( |x|X)\]\s*"#, options: .regularExpression) {
                    let done = text[box].lowercased().contains("x")
                    text = String(text[box.upperBound...])
                    cls = done ? " class=\"task done\"" : " class=\"task\""
                    text = (done ? "<span class=\"box\">✓</span>" : "<span class=\"box\"></span>") + inline(text)
                } else { text = inline(text) }
                out.append("<li\(cls)>" + text)
                i += 1; continue
            }
            // A line that continues a list item
            if !listStack.isEmpty && indent >= 2 { out.append(" " + inline(line)); i += 1; continue }
            closeLists()
            para.append(line)
            i += 1
        }
        flushPara(); closeLists()
        return out.joined(separator: "\n")
    }

    private static func nextIsListItem(_ lines: [String], _ i: Int) -> Bool {
        guard i < lines.count else { return false }
        return lines[i].trimmingCharacters(in: .whitespaces).range(of: #"^([-*+]|\d+[.)])\s+"#, options: .regularExpression) != nil
    }

    private static func cells(_ row: String) -> [String] {
        var r = row.trimmingCharacters(in: .whitespaces)
        if r.hasPrefix("|") { r.removeFirst() }
        if r.hasSuffix("|") { r.removeLast() }
        return r.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Inline markup on escaped text. Code spans are cut out first, so their content stays literal.
    static func inline(_ s: String) -> String {
        var codes: [String] = []
        var text = ""
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "`") {
            text += rest[..<open]
            let after = rest[rest.index(after: open)...]
            if let close = after.firstIndex(of: "`") {
                codes.append(String(after[..<close])); text += "\u{0}\(codes.count - 1)\u{0}"
                rest = after[after.index(after: close)...]
            } else { text += "`"; rest = after }
        }
        text += rest
        var h = esc(text)
        // The link text can hold one level of brackets, as in "[[team] Task name](url)".
        h = h.replacingOccurrences(of: #"\[((?:[^\[\]]|\[[^\[\]]*\])+)\]\((https?://[^)\s]+)\)"#, with: "<a href=\"$2\">$1</a>", options: .regularExpression)
        h = h.replacingOccurrences(of: #"(?<![\">])(https?://[^\s<]+)"#, with: "<a href=\"$1\">$1</a>", options: .regularExpression)
        h = h.replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "<strong>$1</strong>", options: .regularExpression)
        h = h.replacingOccurrences(of: #"__([^_]+)__"#, with: "<strong>$1</strong>", options: .regularExpression)
        h = h.replacingOccurrences(of: #"(?<![\w*])\*([^*\s][^*]*)\*(?!\w)"#, with: "<em>$1</em>", options: .regularExpression)
        h = h.replacingOccurrences(of: #"(?<![\w_])_([^_\s][^_]*)_(?![\w])"#, with: "<em>$1</em>", options: .regularExpression)
        for (n, c) in codes.enumerated() { h = h.replacingOccurrences(of: "\u{0}\(n)\u{0}", with: "<code>" + esc(c) + "</code>") }
        return h
    }

    /// A full page in the app's palette.
    static func page(_ md: String) -> String {
        let base = Int(Theme.s(11.2))
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <style>
        :root { --bg:#e4ddcf; --surface:#d3dac4; --sunk:#c7cfb6; --ink:#332b23; --muted:#6b6253; --line:#c2c9b0; --accent:#7a5a40; --ok:#4d6740; }
        html { background: var(--bg); }
        body { font: \(base)px/1.6 -apple-system, "SF Pro Text", "Helvetica Neue", sans-serif; color: var(--ink); margin: 0; padding: 18px 22px 40px; max-width: 760px; }
        h1, h2, h3, h4 { font-weight: 600; line-height: 1.25; margin: 1.4em 0 .5em; }
        h1 { font-size: 1.55em; font-weight: 500; margin-top: .2em; }
        h2 { font-size: 1.2em; padding-bottom: .25em; border-bottom: 1px solid var(--line); }
        h3 { font-size: 1.05em; color: var(--accent); }
        h4 { font-size: .9em; text-transform: uppercase; letter-spacing: .06em; color: var(--muted); }
        p { margin: .5em 0 .8em; }
        a { color: var(--accent); }
        strong { font-weight: 600; }
        code { font: 12.5px/1.4 "SF Mono", Menlo, monospace; background: var(--surface); border-radius: 4px; padding: .1em .35em; }
        pre { background: var(--sunk); border-radius: 10px; padding: 12px 14px; overflow-x: auto; }
        pre code { background: none; padding: 0; }
        blockquote { margin: .8em 0; padding: .4em 1em; border-left: 3px solid var(--accent); background: var(--surface); border-radius: 0 8px 8px 0; color: var(--muted); }
        ul, ol { padding-left: 1.4em; margin: .4em 0 .8em; }
        li { margin: .2em 0; }
        li.task { list-style: none; margin-left: -1.3em; }
        .box { display: inline-block; width: 1em; height: 1em; line-height: 1em; text-align: center; font-size: .8em; margin-right: .5em;
               border: 1.5px solid var(--muted); border-radius: 4px; vertical-align: -.1em; color: #fff; }
        li.done .box { background: var(--ok); border-color: var(--ok); }
        li.done { color: var(--muted); }
        hr { border: 0; border-top: 1px solid var(--line); margin: 1.4em 0; }
        .table { overflow-x: auto; margin: .6em 0 1em; }
        table { border-collapse: collapse; font-size: 13px; background: var(--surface); border-radius: 8px; overflow: hidden; }
        th, td { padding: 6px 10px; border-bottom: 1px solid var(--line); text-align: left; vertical-align: top; }
        th { background: var(--sunk); font-weight: 600; }
        </style></head><body>
        \(html(md))
        </body></html>
        """
    }
}

/// Shows Markdown as a styled page. Links open in the browser.
struct MarkdownView: NSViewRepresentable {
    let markdown: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let v = WKWebView(frame: .zero, configuration: config)
        v.navigationDelegate = context.coordinator
        v.setValue(false, forKey: "drawsBackground")
        return v
    }

    func updateNSView(_ v: WKWebView, context: Context) {
        guard context.coordinator.shown != markdown else { return }
        context.coordinator.shown = markdown
        v.loadHTMLString(Markdown.page(markdown), baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var shown: String?
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url, url.scheme == "https" || url.scheme == "http" {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(action.navigationType == .other ? .allow : .cancel)
        }
    }
}
