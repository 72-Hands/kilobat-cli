import Foundation

extension KilobatCLI {
    private static var usageLine: String {
        let style = Terminal.output
        return style.line([(.muted, "Usage  "), (.text, "kilobat <command> [options]"), (.muted, "  \(style.dot)  kb for short")])
    }

    static func quickHelp(includeHeading: Bool = true) -> String {
        let style = Terminal.output
        let examples = [
            ("kb traffic watch", "Live per-app traffic"),
            ("kilobat connection diagnose", "Find what is wrong with this network"),
            ("kilobat speed run", "Speed and loaded latency")
        ]
        let groups = [
            ("Monitor", [("traffic show", "Live per-app traffic and session budget"),
                         ("usage list", "Export locally recorded usage history"),
                         ("bandwidth show", "Sent and received for one app or all")]),
            ("Diagnose", [("connection diagnose", "Wi-Fi, router, internet and DNS checks"),
                          ("speed run", "Speed, loaded latency and call verdicts"),
                          ("radar show", "Signal score and best-spot finder")]),
            ("Control", [("profiles list", "List or select a profile"),
                         ("rules block", "Save a block rule"),
                         ("awake run", "Keep the Mac awake, network-aware")]),
            ("Setup", [("schema", "Inspect commands and JSON output"),
                       ("doctor", "Check your setup"),
                       ("completion", "Print a shell completion script")])
        ]
        func section(_ title: String, _ items: [(String, String)], width: Int, start: Bool = false) -> String {
            let prefix = start ? style.arrow + " " : "  "
            let rows = items.map { command, summary in
                style.line([(.accent, prefix), (.text, pad(command, width)), (.secondary, summary)], indent: prefix.count)
            }
            return ([Terminal.bold(title)] + rows).joined(separator: "\n")
        }
        var sections = includeHeading ? [style.heading] : []
        sections += [usageLine, section("Start here", examples, width: (examples.map { $0.0.count }.max() ?? 0) + 3, start: true)]
        let featured = groups.flatMap { $0.1.map { $0.0 } }
        let width = (featured.map(\.count).max() ?? 0) + 2
        for (title, items) in groups { sections.append(section(title, items, width: width)) }
        var options: [(TerminalStyle.Role, String)] = [(.text, "  -o human|json|jsonl")]
        for option in ["--non-interactive", "--no-color", "-q", "-v"] { options += [(.muted, " \(style.dot) "), (.text, option)] }
        let remaining = Set(CLICommands.routes.map(\.name)).subtracting(featured).count
        let footer = "  kilobat <command> --help for details \(style.dot) kilobat help --all for \(remaining) more"
        sections.append([Terminal.bold("Options"), style.line(options), style.line([(.muted, footer)])].joined(separator: "\n"))
        return sections.joined(separator: "\n\n")
    }

    static func referenceLine(_ raw: String) -> String {
        let style = Terminal.output
        var text = raw
        if style.depth == .dumb {
            for (symbol, fallback) in [("·", "-"), ("↑↓", "j/k"), ("…", "..."), ("→", "->"), ("–", "-"),
                                       ("≤", "<="), ("›", ">"), ("’", "'"), ("é", "e")] {
                text = text.replacingOccurrences(of: symbol, with: fallback)
            }
        }
        if text.isEmpty { return "" }
        if text.hasPrefix("Usage: ") {
            return style.line([(.muted, "Usage  "), (.text, String(text.dropFirst(7)))])
        }
        if !text.hasPrefix(" ") {
            return style.line([(text.hasSuffix(".") ? .muted : .bold, text)])
        }
        let body = text.drop(while: { $0 == " " })
        if body.startIndex != text.endIndex, let gap = body.range(of: "  ") {
            return style.line([(.text, String(text[..<gap.lowerBound])), (.secondary, String(text[gap.lowerBound...]))])
        }
        return style.line([(text.hasPrefix("      ") ? .secondary : .text, text)])
    }
}
