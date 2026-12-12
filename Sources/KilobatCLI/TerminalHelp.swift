import Foundation

extension KilobatCLI {
    private static var usageLine: String {
        let style = Terminal.output
        return style.line([(.muted, "Usage  "), (.text, "kilobat <command> [options]"), (.muted, "  \(style.dot)  kb for short")])
    }

    static func quickHelp(includeHeading: Bool = true) -> String {
        let style = Terminal.output
        let examples = [
            ("kb status --watch", "Live per-app traffic"),
            ("kilobat diagnose", "Find what is wrong with this network"),
            ("kilobat speedtest", "Speed and loaded latency")
        ]
        let groups = [
            ("Monitor", [("status", "Live per-app traffic and session budget"),
                         ("report", "Export locally recorded usage history"),
                         ("bandwidth", "Sent and received for one app or all")]),
            ("Diagnose", [("diagnose", "Wi-Fi, router, internet and DNS checks"),
                          ("speedtest", "Speed, loaded latency and call verdicts"),
                          ("radar", "Signal score and best-spot finder")]),
            ("Control", [("profile", "List or select a profile"),
                         ("block", "Save a block rule"),
                         ("awake", "Keep the Mac awake, network-aware")]),
            ("Setup", [("menu", "Open the interactive menu"),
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
        sections += [usageLine, section("Start here", examples, width: 20, start: true)]
        let featured = groups.flatMap { $0.1.map { $0.0 } }
        let width = (featured.map(\.count).max() ?? 0) + 2
        for (title, items) in groups { sections.append(section(title, items, width: width)) }
        var options: [(TerminalStyle.Role, String)] = [(.text, "  --json")]
        for option in ["--no-color", "--help", "--version"] { options += [(.muted, " \(style.dot) "), (.text, option)] }
        // The completion list omits the menu and these two shorthand commands.
        let remaining = Set(commands.map(\.name)).union(["menu", "version", "watch"]).subtracting(featured).count
        let footer = "  kilobat <command> --help for details \(style.dot) kilobat help --all for \(remaining) more"
        sections.append([Terminal.bold("Options"), style.line(options), style.line([(.muted, footer)])].joined(separator: "\n"))
        return sections.joined(separator: "\n\n")
    }

    static func referenceHelp() -> String {
        [Terminal.output.heading, usageLine, reference.components(separatedBy: "\n").map(referenceLine).joined(separator: "\n")]
            .joined(separator: "\n\n")
    }

    /// Keep the original plain usage catalogue as the source for topic lookup.
    /// Style it only after filtering, so colour and wrapping cannot hide commands.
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
