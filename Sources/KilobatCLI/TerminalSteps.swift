import Darwin
import Foundation
import KilobatCore

/// Human progress goes to stderr. A redirected stream receives just the
/// resolved steps, even when colour is forced for other output.
struct TerminalSteps {
    enum State { case running, waiting, done, failed, skipped }
    private let style = Terminal.diagnostic
    private let tty = isatty(STDERR_FILENO) == 1
    private let ascii = Terminal.plain
    private var liveRows = 0

    init?(_ title: String) {
        guard let output = CLIOutput.active, output.format == .human, !output.options.quiet else { return nil }
        if tty && Terminal.environment["KILOBAT_STEPS_OPEN"] != "1" {
            row(.muted, "┌", [(.bold, title)])
        }
    }

    private func clean(_ text: String) -> String {
        let text = Terminal.oneLine(text)
        guard ascii else { return text }
        return text.replacingOccurrences(of: "…", with: "...").replacingOccurrences(of: "›", with: ">")
            .replacingOccurrences(of: "·", with: "-").replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "–", with: "-").folding(options: .diacriticInsensitive, locale: nil)
    }

    private func sentence(_ text: String) {
        let words = clean(text)
        CLIOutput.stepLine(words + (words.last.map { ".!?".contains($0) } == true ? "" : "."))
    }

    @discardableResult
    private func row(_ role: TerminalStyle.Role, _ glyph: String, _ body: [(TerminalStyle.Role, String)],
                     replacing: Int = 0, closing: Bool = false) -> Int {
        guard tty else { return 0 }
        let edge = ascii && ["┌", "│", "└"].contains(glyph) ? "|" : glyph
        let rail = style.paint(.muted, ascii ? "|" : "│")
        let lines = style.line(body, indent: 0, inset: 3).components(separatedBy: "\n")
        var result = style.paint(role, edge)
        if !body.isEmpty { result += "  " + lines.joined(separator: "\n" + rail + "  ") }
        CLIOutput.stepLine(result, replacing: replacing, open: !closing)
        return lines.count
    }

    mutating func step(_ state: State, _ title: String) {
        let live = state == .running || state == .waiting
        guard tty else {
            if !live { sentence(title) }
            return
        }
        let mark: (TerminalStyle.Role, String) = switch state {
        case .running: (.accent, ascii ? ">" : "●")
        case .waiting: (.accent, ascii ? "*" : "◆")
        case .done: (.success, ascii ? "+" : "✓")
        case .failed: (.failure, ascii ? "x" : "✕")
        case .skipped: (.muted, ascii ? "o" : "○")
        }
        let count = row(mark.0, mark.1, [(.bold, clean(title))], replacing: liveRows)
        liveRows = live && style.depth != .dumb ? count : 0
    }

    mutating func group() {
        liveRows = 0
        row(.muted, "│", [])
    }

    func detail(_ text: String) { row(.muted, "│", [(.secondary, clean(text))]) }

    func action(_ number: Int, _ text: String, url: String? = nil) {
        guard tty else { sentence(text + (url.map { " " + $0 } ?? "")); return }
        var spans: [(TerminalStyle.Role, String)] = [(.muted, String(number)), (.text, "  " + clean(text))]
        if let url { spans += [(.text, "  "), (.url, url)] }
        row(.muted, "│", spans)
    }

    func close(_ command: String, _ summary: String) {
        row(.muted, "└", [(.accent, ascii ? "->" : "→"), (.bold, " " + command),
                        (.secondary, "  " + summary)], closing: true)
    }

    mutating func downloads(_ lists: [ProtectionList], state: ProtectionState) {
        for list in lists {
            if let error = state.lists[list.id]?.error {
                step(.failed, "Could not refresh " + list.name)
                detail(error)
            } else {
                step(.done, "Checked " + list.name)
            }
        }
        group()
        step(.running, "Building the filter index")
    }
}
