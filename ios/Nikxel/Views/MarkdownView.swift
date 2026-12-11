import SwiftUI
import UIKit

/// Renders the Markdown Nikxel writes: headings, bullets, task boxes, numbered
/// lists, quotes, rules and fenced code (the Agent Prompts, with a Copy button).
struct MarkdownView: View {
    var markdown: String
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            ForEach(Array(MarkdownBlock.parse(markdown).enumerated()), id: \.offset) { _, b in
                block(b)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder private func block(_ b: MarkdownBlock) -> some View {
        switch b {
        case .heading(let level, let text):
            Text(inline(text))
                .font(Theme.font(level == 1 ? 24 : level == 2 ? 19 : 16, .bold))
                .foregroundStyle(level == 1 ? Theme.ink : level == 2 ? Theme.ink : Theme.ink2)
                .padding(.top, level <= 2 && !compact ? 10 : 4)
        case .bullet(let indent, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(indent > 0 ? "◦" : "•").foregroundStyle(Theme.muted)
                Text(inline(text)).foregroundStyle(Theme.ink)
            }
            .font(Theme.font(16))
            .padding(.leading, CGFloat(indent) * 16)
        case .task(let done, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: done ? "checkmark.square.fill" : "square")
                    .foregroundStyle(done ? Theme.accent : Theme.muted)
                Text(inline(text)).foregroundStyle(Theme.ink).strikethrough(done, color: Theme.muted)
            }
            .font(Theme.font(16))
        case .numbered(let n, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(n).").foregroundStyle(Theme.muted).monospacedDigit()
                Text(inline(text)).foregroundStyle(Theme.ink)
            }
            .font(Theme.font(16))
        case .quote(let text):
            Text(inline(text))
                .font(Theme.font(16)).italic().foregroundStyle(Theme.ink2)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.line2).frame(width: 3) }
        case .code(let code):
            CodeBlock(code: code)
        case .rule:
            Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 6)
        case .paragraph(let text):
            Text(inline(text)).font(Theme.font(16)).foregroundStyle(Theme.ink).lineSpacing(3)
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

struct CodeBlock: View {
    var code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Button {
                UIPasteboard.general.string = code
                copied = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .font(Theme.font(13, .semibold))
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12).padding(.top, 8)
            Text(code)
                .font(.system(size: 13.5, design: .monospaced))
                .foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.bottom, 14).padding(.top, 4)
        }
        .background(Theme.paper2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

enum MarkdownBlock: Equatable {
    case heading(Int, String)
    case bullet(Int, String)
    case task(Bool, String)
    case numbered(Int, String)
    case quote(String)
    case code(String)
    case rule
    case paragraph(String)

    static func parse(_ md: String) -> [MarkdownBlock] {
        var out: [MarkdownBlock] = []
        var para: [String] = []
        var code: [String]?
        func flush() { if !para.isEmpty { out.append(.paragraph(para.joined(separator: " "))); para = [] } }

        for raw in md.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let c = code { out.append(.code(c.joined(separator: "\n"))); code = nil } else { flush(); code = [] }
                continue
            }
            if code != nil { code!.append(raw); continue }
            if line.isEmpty { flush(); continue }
            let indent = (raw.prefix { $0 == " " }.count) / 2
            if let m = line.firstMatch(of: #/^(#{1,6})\s+(.*)$/#) {
                flush(); out.append(.heading(m.1.count, String(m.2)))
            } else if let m = line.firstMatch(of: #/^[-*+]\s+\[( |x|X)\]\s+(.*)$/#) {
                flush(); out.append(.task(m.1 != " ", String(m.2)))
            } else if line == "---" || line == "***" {
                flush(); out.append(.rule)
            } else if let m = line.firstMatch(of: #/^[-*+]\s+(.*)$/#) {
                flush(); out.append(.bullet(indent, String(m.1)))
            } else if let m = line.firstMatch(of: #/^(\d+)[.)]\s+(.*)$/#) {
                flush(); out.append(.numbered(Int(m.1) ?? 1, String(m.2)))
            } else if line.hasPrefix(">") {
                flush(); out.append(.quote(line.dropFirst().trimmingCharacters(in: .whitespaces)))
            } else {
                para.append(line)
            }
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flush()
        return out
    }
}

/// A PDF of a note, through the print system (the Mac offers PDF and Word too).
enum PDFExport {
    static func make(_ note: Note) -> URL? {
        let html = """
        <html><head><meta charset="utf-8"><style>
        body{font:12pt -apple-system,Helvetica;color:#111;line-height:1.45}
        h1{font-size:20pt}h2{font-size:15pt;margin-top:18pt}h3{font-size:12.5pt}
        pre{background:#f2efe7;padding:10pt;border-radius:6pt;white-space:pre-wrap;font:9.5pt Menlo}
        li{margin:2pt 0}
        </style></head><body>\(htmlBody(note.markdown))</body></html>
        """
        let fmt = UIMarkupTextPrintFormatter(markupText: html)
        let r = UIPrintPageRenderer()
        r.addPrintFormatter(fmt, startingAtPageAt: 0)
        let page = CGRect(x: 0, y: 0, width: 595.2, height: 841.8) // A4
        r.setValue(page, forKey: "paperRect")
        r.setValue(page.insetBy(dx: 48, dy: 54), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, page, nil)
        for i in 0..<r.numberOfPages { UIGraphicsBeginPDFPage(); r.drawPage(at: i, in: UIGraphicsGetPDFContextBounds()) }
        UIGraphicsEndPDFContext()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(note.stem).pdf")
        return (try? data.write(to: url, options: .atomic)) != nil ? url : nil
    }

    static func htmlBody(_ md: String) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        func inline(_ s: String) -> String {
            esc(s).replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "<b>$1</b>", options: .regularExpression)
                .replacingOccurrences(of: #"`(.+?)`"#, with: "<code>$1</code>", options: .regularExpression)
        }
        var out = "", inList = false
        func close() { if inList { out += "</ul>"; inList = false } }
        for b in MarkdownBlock.parse(md) {
            switch b {
            case .bullet(_, let t), .numbered(_, let t):
                if !inList { out += "<ul>"; inList = true }; out += "<li>\(inline(t))</li>"
            case .task(let d, let t):
                if !inList { out += "<ul>"; inList = true }; out += "<li>\(d ? "☑" : "☐") \(inline(t))</li>"
            default:
                close()
                switch b {
                case .heading(let l, let t): out += "<h\(l)>\(inline(t))</h\(l)>"
                case .paragraph(let t): out += "<p>\(inline(t))</p>"
                case .quote(let t): out += "<blockquote>\(inline(t))</blockquote>"
                case .code(let c): out += "<pre>\(esc(c))</pre>"
                case .rule: out += "<hr>"
                default: break
                }
            }
        }
        close()
        return out
    }
}
