/// A message for the main screen: a few words for the top line and, behind a tap, what it means and what to do.
/// The text goes to the screen only; the recording has its own lines.
struct Notice: Equatable {
    enum Level: Int { case info, warning, alarm }
    /// A button below the detail.
    enum Action { case openSettings, changeAdapter }

    var title: String
    var detail: String?
    var level: Level = .info
    var action: Action?

    init(_ title: String, detail: String? = nil, level: Level = .info, action: Action? = nil) {
        self.title = title
        self.detail = detail
        self.level = level
        self.action = action
    }

    /// Which one the top line shows: the most serious first, equal ones in the order given. `fresh`, a message that
    /// has only just come up (often the answer to a tap), goes in front of all of them for a few seconds.
    static func ordered(_ standing: [Notice], message: Notice?, fresh: Bool) -> [Notice] {
        let all = (message.map { [$0] } ?? []) + standing
        let sorted = all.enumerated().sorted { a, b in
            a.element.level.rawValue != b.element.level.rawValue ? a.element.level.rawValue > b.element.level.rawValue : a.offset < b.offset
        }.map(\.element)
        guard fresh, let m = message, let i = sorted.firstIndex(of: m) else { return sorted }
        return [m] + sorted[..<i] + sorted[(i + 1)...]
    }
}
