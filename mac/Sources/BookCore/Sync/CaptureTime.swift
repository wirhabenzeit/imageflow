/// When a photo was taken, of two copies of its fact in assets-meta.json. Its time zone gets corrected without any other
/// change of the photo, and a Mac that cannot read the photo never corrects it.
enum CaptureTime {
    /// `capturedAhead`: whether `here` knows the time zone better than `there`, for the same moment and without guessing it.
    static func isAhead(_ here: JObject?, of there: JObject?) -> Bool {
        guard let here, let there, let mine = here.object("captured"), let theirs = there.object("captured"), let offset = mine.string("offset"), !offset.isEmpty, !isGuessed(here) else { return false }
        let time = mine.string("dateTime") ?? "", otherTime = theirs.string("dateTime") ?? ""
        guard let other = theirs.string("offset"), !other.isEmpty else { return sameBytes(time, otherTime) }
        guard let moment = instant(time + offset), moment == instant(otherTime + other) else { return false }
        if isGuessed(there) { return true }
        return !sameBytes(offset, other) && precedes(there.string("verified") ?? "", here.string("verified") ?? "")
    }
    private static func isGuessed(_ fact: JObject) -> Bool { fact.object("extra")?["offsetGuessed"]?.bool == true }

    /// `withCaptureOf`: `there` with the time of `here` where that is ahead. It takes the time `here` was observed too, and
    /// is no longer marked as guessed.
    static func merged(_ there: JObject, with here: JObject?) -> JObject {
        guard let here, isAhead(here, of: there) else { return there }
        let fact = there.shallowCopy()
        fact["captured"] = here["captured"]
        fact["verified"] = here["verified"]
        if let extra = there.object("extra")?.shallowCopy() {
            extra["offsetGuessed"] = nil
            fact["extra"] = extra.isEmpty ? nil : .object(extra)
        }
        return fact
    }

    /// `Date.parse` of a time and its offset, `2026-05-01T10:00:00+02:00`, in milliseconds. Nil for what is written in
    /// another way.
    static func instant(_ text: String) -> Int? {
        var rest = Substring(text).utf8
        func digits(_ count: Int) -> Int? {
            let taken = rest.prefix(count)
            guard taken.count == count, taken.allSatisfy(isDigit) else { return nil }
            rest = rest.dropFirst(count)
            return taken.reduce(0) { $0 * 10 + Int($1 - 0x30) }
        }
        func take(_ character: Unicode.Scalar) -> Bool {
            guard rest.first == UInt8(ascii: character) else { return false }
            rest = rest.dropFirst()
            return true
        }
        guard let year = digits(4), take("-"), let month = digits(2), take("-"), let day = digits(2), take("T"), let hour = digits(2), take(":"), let minute = digits(2) else { return nil }
        var second = 0, millisecond = 0
        if take(":") {
            guard let seconds = digits(2) else { return nil }
            second = seconds
            if take(".") {
                let fraction = rest.prefix(while: isDigit)
                guard !fraction.isEmpty else { return nil }
                rest = rest.dropFirst(fraction.count)
                millisecond = (0..<3).reduce(0) { value, n in value * 10 + (n < fraction.count ? Int(fraction[fraction.index(fraction.startIndex, offsetBy: n)] - 0x30) : 0) }
            }
        }
        var offset = 0
        if !take("Z") {
            let isNegative = take("-")
            guard isNegative || take("+"), let hours = digits(2), take(":"), let minutes = digits(2), hours < 24, minutes < 60 else { return nil }
            offset = (isNegative ? -1 : 1) * (hours * 60 + minutes)
        }
        // A day beyond the end of its month counts on into the next, as in V8.
        guard rest.isEmpty, (1...12).contains(month), (1...31).contains(day), minute < 60, second < 60, hour < 24 || hour == 24 && minute == 0 && second == 0 && millisecond == 0 else { return nil }
        // Days since 1970 in the Gregorian calendar, with years that begin in March, counted from 400 years earlier.
        let y = (month > 2 ? year : year - 1) + 400, m = month > 2 ? month - 3 : month + 9
        let days = 365 * y + y / 4 - y / 100 + y / 400 + (153 * m + 2) / 5 + day - 1 - 719_468 - 146_097
        return ((days * 24 + hour) * 60 + minute - offset) * 60_000 + second * 1000 + millisecond
    }
}
