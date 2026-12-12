import Foundation
import Darwin

/// Human-readable terminal output only. Choose capabilities independently for
/// stdout and stderr so redirecting one never changes the other's formatting.
struct TerminalStyle: Sendable {
    enum Depth { case dumb, plain, ansi16, ansi256, trueColour }
    enum Role {
        case text, bold, accent, name, secondary, muted, success, warning, failure, tile, mark, url
    }
    let depth: Depth
    let light: Bool
    let descriptor: Int32
    private let columns: Int?

    init(_ descriptor: Int32, noColor: Bool) {
        self.descriptor = descriptor
        let env = ProcessInfo.processInfo.environment
        let term = env["TERM"]?.lowercased() ?? ""
        let force = env["CLICOLOR_FORCE"].map { !$0.isEmpty && $0 != "0" } ?? false
        let disableColour = noColor || env["NO_COLOR"]?.isEmpty == false ||
            ["1", "true", "yes", "on"].contains(env["KILOBAT_NO_COLOR"]?.lowercased() ?? "")
        if term == "dumb" || (descriptor == STDOUT_FILENO && env["LC_ALL"] == "C") { depth = .dumb }
        else if disableColour || (!force && isatty(descriptor) == 0) { depth = .plain }
        else if ["truecolor", "24bit"].contains(env["COLORTERM"]?.lowercased() ?? "") || term.hasSuffix("-direct") { depth = .trueColour }
        else if term.contains("256color") { depth = .ansi256 }
        else { depth = .ansi16 }
        columns = env["COLUMNS"].flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        let bg = env["COLORFGBG"]?.components(separatedBy: ";").last.flatMap(Int.init) ?? 0
        switch bg {
        case 7, 9...15, 244...255: light = true
        case 16...231:
            let levels = [0, 95, 135, 175, 215, 255], i = bg - 16
            light = 299 * levels[i / 36] + 587 * levels[i / 6 % 6] + 114 * levels[i % 6] >= 128_000
        default: light = false
        }
    }

    var width: Int {
        if let columns { return columns }
        var size = winsize()
        return ioctl(descriptor, TIOCGWINSZ, &size) == 0 && size.ws_col > 0 ? Int(size.ws_col) : 80
    }

    var coloured: Bool { depth != .plain && depth != .dumb }
    private func colour(_ rgb: Int, _ index: Int, _ ansi: Int, background: Bool = false) -> String {
        let prefix = background ? 48 : 38
        switch depth {
        case .trueColour: return Terminal.marker("\(prefix);2;\(rgb >> 16);\(rgb >> 8 & 255);\(rgb & 255)")
        case .ansi256: return Terminal.marker("\(prefix);5;\(index)")
        case .ansi16: return Terminal.marker(String(ansi + (background ? 10 : 0)))
        case .plain, .dumb: return ""
        }
    }

    func paint(_ role: Role, _ text: String) -> String {
        guard coloured, role != .text, !text.isEmpty else { return text }
        let bold = Terminal.marker("1")
        let prefix: String
        switch role {
        case .text: return text
        case .bold: prefix = bold
        case .url: prefix = Terminal.marker("4") + (depth == .trueColour ? Terminal.marker(light ? "58;2;110;110;110" : "58;2;143;143;143") : "")
        case .accent, .name:
            prefix = (role == .name ? bold : "") + (light ? colour(0x5b3fd9, 62, 95) : colour(0xb096fa, 141, 95))
        case .secondary: prefix = light ? colour(0x565656, 240, 30) : colour(0xa8a8a8, 248, 37)
        case .muted: prefix = colour(light ? 0x6e6e6e : 0x8f8f8f, light ? 242 : 245, 90)
        case .success: prefix = light ? colour(0x1a7f37, 29, 32) : colour(0x30d158, 77, 32)
        case .warning: prefix = light ? colour(0x9a5b00, 94, 33) : colour(0xff9f0a, 214, 33)
        case .failure: prefix = light ? colour(0xc4271d, 160, 31) : colour(0xff453a, 203, 31)
        case .tile: prefix = colour(0x5b3fd9, 62, 95)
        case .mark: prefix = bold + colour(0xffffff, 231, 97) + colour(0x5b3fd9, 62, 95, background: true)
        }
        return prefix + text + Terminal.marker("0")
    }

    var dot: String { depth == .dumb ? "-" : "·" }
    var arrow: String { depth == .dumb ? "->" : "→" }
    var cross: String { depth == .dumb ? "x" : "✕" }

    /// Wrap visible text before adding ANSI sequences. Keep arguments intact,
    /// preserve alignment gaps, and restart each style on continuation lines.
    func line(_ spans: [(Role, String)], indent: Int = 2, inset: Int = 0) -> String {
        let limit = max(1, width - inset)
        var output = "", column = 0, gap = 0
        for (role, value) in spans {
            var run = ""
            let clean = value.filter { !$0.isNewline && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) }
            for word in clean.split(separator: " ", omittingEmptySubsequences: false) {
                if !word.isEmpty {
                    let cells = word.reduce(0) { $0 + max(1, $1.unicodeScalars.map { Int(wcwidth(Int32($0.value))) }.max() ?? 1) }
                    if column > 0 && column + gap + cells > limit {
                        output += paint(role, run) + "\n"
                        run = ""
                        column = 0
                        gap = min(indent, max(0, limit - cells))
                    }
                    let spaces = String(repeating: " ", count: gap)
                    if run.isEmpty { output += spaces } else { run += spaces }
                    run += word
                    column += gap + cells
                    gap = 0
                }
                gap += 1
            }
            gap -= 1
            output += paint(role, run)
        }
        return output
    }

    private let tagline = "Your network, out of the dark"
    var wordmark: String {
        if depth == .dumb { return "[k] kilobat - " + tagline }
        let top = coloured ? paint(.tile, "▄▄▄▄▄") : "┌───┐"
        let middle = coloured ? paint(.mark, "  k  ") : "│ k │"
        let bottom = coloured ? paint(.tile, "▀▀▀▀▀") : "└───┘"
        let header = " \(top)\n \(middle)  " + paint(.bold, "kilobat")
        let label = "\n \(bottom)  " + paint(.muted, "72 hands")
        if width >= 17 + tagline.count { return header + "  " + paint(.secondary, tagline) + label }
        return header + label + "\n" + line([(.secondary, " " + tagline)], indent: 1)
    }

    var heading: String { line([(.name, "kilobat"), (.secondary, "  " + tagline)]) }

    func error(title: String, message: String, suggestion: String, code: String, status: Int32) -> String {
        [
            line([(.failure, cross), (.bold, " " + title)]),
            line([(.secondary, "  " + message)]),
            line([(.secondary, "  Try: "), (.bold, suggestion)]),
            line([(.muted, "  \(code) \(dot) exit \(status)")])
        ].joined(separator: "\n")
    }
}
