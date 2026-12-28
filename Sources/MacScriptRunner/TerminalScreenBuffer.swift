import Foundation

/// A plain-text terminal screen for line-oriented interactive CLI prompts.
/// Escape/UTF-8 parser state is retained across arbitrary PTY read boundaries.
final class TerminalScreenBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var lines: [[Unicode.Scalar]] = [[]]
    private var scrollback: [String] = []
    private var row = 0
    private var column = 0
    private var state = 0 // text, escape, CSI, OSC, OSC-escape
    private var sequence = ""

    func consume(_ data: Data) -> (text: String, cursor: Int?) {
        lock.lock()
        defer { lock.unlock() }
        bytes.append(data)
        var decoded = String(data: bytes, encoding: .utf8)
        var tail = 0
        if decoded == nil {
            for count in 1...min(3, bytes.count) {
                if let prefix = String(data: bytes.dropLast(count), encoding: .utf8) {
                    decoded = prefix
                    tail = count
                    break
                }
            }
        }
        let chunk = decoded ?? String(decoding: bytes, as: UTF8.self)
        bytes = tail > 0 ? Data(bytes.suffix(tail)) : Data()
        for scalar in chunk.unicodeScalars { accept(scalar) }
        let rendered = scrollback + lines.map { String(String.UnicodeScalarView($0)) }
        let text = rendered.joined(separator: "\n")
        guard row < lines.count - 1 else { return (text, nil) }
        // NSTextView indexes UTF-16, while the PTY buffer indexes scalars.
        let start = rendered.prefix(scrollback.count + row).reduce(0) { $0 + $1.utf16.count + 1 }
        let offset = lines[row].prefix(column).reduce(0) { $0 + $1.utf16.count }
        return (text, start + offset)
    }

    private func accept(_ scalar: Unicode.Scalar) {
        switch state {
        case 1:
            if scalar == "[" { state = 2; sequence = "" }
            else if scalar == "]" { state = 3 }
            else { state = 0 }
        case 2:
            if (0x40...0x7e).contains(scalar.value) {
                control(scalar)
                state = 0
            } else if sequence.utf8.count < 128 { sequence.unicodeScalars.append(scalar) }
            else { state = 0 }
        case 3:
            if scalar.value == 7 { state = 0 }
            else if scalar.value == 27 { state = 4 }
        case 4:
            state = scalar == "\\" ? 0 : 3
        default:
            switch scalar.value {
            case 27: state = 1
            case 13: column = 0
            case 10:
                row += 1
                column = 0
                ensureRow()
            case 8: column = max(0, column - 1)
            case 9:
                let end = (column / 8 + 1) * 8
                while column < end { write(" ") }
            case 0...31, 127: break
            default: write(scalar)
            }
        }
    }

    private func ensureRow() {
        while lines.count <= row { lines.append([]) }
    }

    private func write(_ scalar: Unicode.Scalar) {
        ensureRow()
        while lines[row].count < column { lines[row].append(" ") }
        if column < lines[row].count { lines[row][column] = scalar }
        else { lines[row].append(scalar) }
        column += 1
    }

    private func control(_ final: Unicode.Scalar) {
        let values = sequence.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        let first = values.first ?? 0
        let step = min(10000, max(1, first))
        ensureRow()
        switch final {
        case "A": row = max(0, row - step)
        case "B": row = min(lines.count - 1, row + step)
        case "C": column = min(10000, column + step)
        case "D": column = max(0, column - step)
        case "G": column = step - 1
        case "H", "f":
            row = min(lines.count - 1, step - 1)
            column = min(10000, max(1, values.count > 1 ? values[1] : 1)) - 1
        case "K":
            if first == 2 { lines[row] = [] }
            else if first == 1 {
                for index in 0..<min(column + 1, lines[row].count) { lines[row][index] = " " }
            } else if column < lines[row].count { lines[row].removeSubrange(column...) }
        case "J":
            if first == 2 {
                // clear(1) clears the active screen, not the application's result log.
                var previous = lines.map { String(String.UnicodeScalarView($0)) }
                while previous.last?.isEmpty == true { previous.removeLast() }
                scrollback.append(contentsOf: previous)
                lines = [[]]; row = 0; column = 0
            } else if first == 3 {
                // Do not allow a subprocess to erase the persisted result history.
            }
            else if first == 0 {
                if column < lines[row].count { lines[row].removeSubrange(column...) }
                if row + 1 < lines.count { lines.removeSubrange((row + 1)...) }
            }
        default: break // SGR colors, cursor visibility and other non-text modes
        }
    }
}
