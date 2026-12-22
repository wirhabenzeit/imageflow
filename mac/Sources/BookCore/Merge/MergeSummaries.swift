import Foundation

// How conflicts name the values of both sides.

/// `String(number)`: unlike JSON, it names the numbers that are not finite.
func scriptText(_ n: Double) -> String { n.isNaN ? "NaN" : n.isInfinite ? (n < 0 ? "-Infinity" : "Infinity") : JSONText.number(n) }

/// What a scalar is called in a message; nil for a list or a record.
private func shortValue(_ value: JSON?) -> String? {
    switch value {
    case nil: return "None"
    case .number(let n): return scriptText(n)
    case .bool(let b): return b ? "true" : "false"
    case .string(let s):
        var clean = String.UnicodeScalarView(), space = false
        for c in trimmed(s).unicodeScalars {
            if jsSpaces.contains(c.value) { space = true; continue }
            if space { clean.append(" "); space = false }
            clean.append(c)
        }
        let units = Array(String(clean).utf16)
        // Cutting at 35 UTF-16 units can halve a character; the half is U+FFFD here, a lone surrogate in JavaScript.
        return "“" + (units.count > 36 ? String(decoding: units[..<35], as: UTF16.self) + "…" : String(clean)) + "”"
    default: return nil
    }
}
/// `Number(x.toFixed(2))`: an exact tie rounds up, where C's `%.2f` rounds it to even.
private func twoDecimals(_ x: Double) -> Double {
    guard abs(x) < 1e15 else { return x }
    let eighths = abs(x) * 8
    if eighths == eighths.rounded(), eighths.truncatingRemainder(dividingBy: 2) == 1 { return (x < 0 ? -1 : 1) * ((abs(x) * 100).rounded(.down) + 1) / 100 }
    return Double(String(format: "%.2f", x)) ?? x
}
/// `Math.round(x * 100)`: halves go up.
private func percent(_ x: Double) -> String { let v = x * 100, down = v.rounded(.down); return JSONText.number(v - down >= 0.5 ? down + 1 : down) }

func summarizeValue(_ value: JSON?, _ fallback: String) -> String {
    if let scalar = shortValue(value) { return scalar }
    guard let o = value?.object, let x = o.number("centerX"), let y = o.number("centerY") else { return fallback }
    if let zoom = o.number("zoom") { return "Zoom \(JSONText.number(twoDecimals(zoom)))× (\(percent(x))%, \(percent(y))%)" }
    return "Focus (\(percent(x))%, \(percent(y))%)"
}
func conflictDetail(_ label: String, _ local: JSON?, _ remote: JSON?, _ winner: MergeSide) -> String {
    guard let l = shortValue(local), let r = shortValue(remote) else { return label }
    return winner == .remote ? "\(label) (kept \(r); this Mac had \(l))" : "\(label) (kept \(l); other Mac had \(r))"
}
/// The path that names a source, or `fallback` for one without a path to show (linked, or a photo of another app).
func summarizeSource(_ path: JSON?, _ fallback: String) -> String { path == nil ? fallback : summarizeValue(path, fallback) }
