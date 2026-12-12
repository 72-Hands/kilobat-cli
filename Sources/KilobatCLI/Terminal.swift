import Foundation
import Darwin

/// Full-screen terminal sessions: single keypresses, an alternate screen and
/// flicker-free redraws. The terminal is restored on exit, Ctrl+C or SIGTERM.
enum Terminal {
    nonisolated(unsafe) private static var saved = termios()
    nonisolated(unsafe) private static var active = false
    nonisolated(unsafe) private static var screen = false
    nonisolated(unsafe) private static var resized = false

    enum Key: Equatable { case up, down, left, right, enter, escape, tab, backspace, char(Character) }

    // Arguments after the delimiter belong to the program launched by awake.
    private static let options = CommandLine.arguments.dropFirst().prefix { $0 != "--" }
    private static let noColor = options.contains("--no-color")
    static let output = TerminalStyle(STDOUT_FILENO, noColor: noColor)
    static let diagnostic = TerminalStyle(STDERR_FILENO, noColor: noColor)
    static var interactive: Bool { output.depth != .dumb && isatty(STDIN_FILENO) == 1 && !piped }
    static var piped: Bool { isatty(STDOUT_FILENO) == 0 }

    static func accent(_ text: String) -> String { output.paint(.accent, text) }
    static func success(_ text: String) -> String { output.paint(.success, text) }
    static func warning(_ text: String) -> String { output.paint(.warning, text) }
    static func failure(_ text: String) -> String { output.paint(.failure, text) }
    static func dim(_ text: String) -> String { output.paint(.secondary, text) }
    static func muted(_ text: String) -> String { output.paint(.muted, text) }
    static func bold(_ text: String) -> String { output.paint(.bold, text) }

    static let done = success(output.depth == .dumb ? "+" : "✓")
    static let failed = failure(output.cross)
    static let live = accent(output.depth == .dumb ? "*" : "●")
    static let pending = muted(output.depth == .dumb ? "o" : "○")
    static let next = accent(output.arrow)
    static let dot = output.dot

    /// `screen: false` takes single keys on the normal screen, so what was just printed stays visible.
    static func enter(screen wanted: Bool = true) {
        guard !active, interactive else { return }
        tcgetattr(STDIN_FILENO, &saved)
        var raw = saved
        raw.c_lflag &= ~tcflag_t(ICANON | ECHO)
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        active = true
        screen = wanted
        // Autowrap off: lines wider than the window are cut instead of wrapping and scrolling.
        if wanted { emit("\u{1b}[?1049h\u{1b}[?25l\u{1b}[?7l\u{1b}[H\u{1b}[2J") }
        signal(SIGINT) { _ in Terminal.leave(); exit(130) }
        signal(SIGTERM) { _ in Terminal.leave(); exit(143) }
        signal(SIGWINCH) { _ in Terminal.resized = true }
    }

    static func leave() {
        guard active else { return }
        active = false
        signal(SIGWINCH, SIG_DFL)
        if screen { emit("\u{1b}[?7h\u{1b}[?25h\u{1b}[?1049l") }
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved)
    }

    /// Repaints in place: home the cursor, overwrite each line, clear what is left. Rows past the window are dropped.
    static func draw(_ lines: [String]) {
        emit("\u{1b}[H" + lines.prefix(height).map { $0 + "\u{1b}[K" }.joined(separator: "\n") + "\u{1b}[J")
    }

    /// Returns a pending keypress without blocking. Reads one key at a time, so
    /// fast typing or a paste arrives as separate keys instead of being dropped.
    static func key() -> Key? {
        guard ready(0), let first = byte() else { return nil }
        switch first {
        case 27:
            guard ready(15), let introducer = byte(), introducer == 91 || introducer == 79, let final = byte() else { return .escape }
            return [65: .up, 66: .down, 67: .right, 68: .left][final]
        case 10, 13: return .enter
        case 9: return .tab
        case 127, 8: return .backspace
        default:
            // UTF-8: the lead byte says how many continuation bytes follow.
            let extra = first >= 0xF0 ? 3 : first >= 0xE0 ? 2 : first >= 0xC0 ? 1 : 0
            var bytes = [first]
            for _ in 0..<extra { if let next = byte() { bytes.append(next) } }
            return String(bytes: bytes, encoding: .utf8)?.first.map(Key.char)
        }
    }

    private static func ready(_ milliseconds: Int32) -> Bool {
        var descriptor = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
        return poll(&descriptor, 1, milliseconds) > 0
    }

    private static func byte() -> UInt8? {
        var value: UInt8 = 0
        return read(STDIN_FILENO, &value, 1) == 1 ? value : nil
    }

    /// Waits up to `seconds` for a keypress while letting other main-actor work run.
    @MainActor static func waitForKey(_ seconds: Double) async -> Key? {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if let key = key() { return key }
            if resized { resized = false; return nil }
            try? await Task.sleep(for: .milliseconds(40))
        } while Date() < deadline
        return nil
    }

    static var height: Int {
        var size = winsize()
        return ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0 && size.ws_row > 0 ? Int(size.ws_row) : 24
    }

    private static func emit(_ text: String) {
        fputs(text, stdout)
        fflush(stdout)
    }
}
