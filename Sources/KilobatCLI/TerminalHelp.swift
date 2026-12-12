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
                style.helpRow(prefix: prefix, label: command, column: prefix.count + width, summary: summary)
            }
            return ([Terminal.bold(title)] + rows).joined(separator: "\n")
        }
        var sections = includeHeading ? [style.heading] : []
        sections += [usageLine, section("Start here", examples, width: (examples.map { $0.0.count }.max() ?? 0) + 3, start: true)]
        let featured = groups.flatMap { $0.1.map { $0.0 } }
        let width = (featured.map(\.count).max() ?? 0) + 2
        for (title, items) in groups { sections.append(section(title, items, width: width)) }
        let options = style.optionList(["-o human|json|jsonl", "--non-interactive", "--no-color", "-q", "-v"])
        let remaining = Set(CLICommands.routes.map(\.name)).subtracting(featured).count
        let footer = "  kilobat <command> --help for details \(style.dot) kilobat help --all for \(remaining) more"
        sections.append([Terminal.bold("Options"), options, style.line([(.muted, footer)])].joined(separator: "\n"))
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
            let summary = body[gap.upperBound...].drop(while: { $0 == " " })
            return style.helpRow(prefix: String(text[..<body.startIndex]), label: String(body[..<gap.lowerBound]),
                                 column: text.count - summary.count, summary: String(summary))
        }
        return style.line([(text.hasPrefix("      ") ? .secondary : .text, text)])
    }
}

private extension TerminalStyle {
    func helpRow(prefix: String, label: String, column: Int, summary: String) -> String {
        let command: [(Role, String)] = [(.accent, prefix), (.text, label)]
        // Keep a usable summary column even when the longest word won't fit beside the command.
        if summary.split(separator: " ").contains(where: { column + $0.count > width }) {
            let inset = prefix.count + 2
            return line(command, indent: prefix.count) + "\n" +
                line([(.text, String(repeating: " ", count: inset)), (.secondary, summary)], indent: inset)
        }
        let gap = String(repeating: " ", count: max(0, column - prefix.count - label.count))
        return line(command + [(.text, gap), (.secondary, summary)], indent: column)
    }

    func optionList(_ options: [String]) -> String {
        var result = "", column = 0
        for (index, option) in options.enumerated() {
            let separator = index + 1 < options.count
            let cells = option.count + (separator ? 2 : 0)
            if column > 0 && column + 1 + cells > width {
                result += "\n"
                column = 0
            }
            let gap = column == 0 ? "  " : " "
            result += gap + option + (separator ? " " + paint(.muted, dot) : "")
            column += gap.count + cells
        }
        return result
    }
}
