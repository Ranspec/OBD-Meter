import Foundation

struct MisfireLog: Codable, Equatable {
    /// Misfires per cylinder since `since` (wall clock); 0 = the monitor for all cylinders together.
    var totals: [Int: Int] = [:]
    var since: Double?
    /// The drive that is running, or the last one: the counts last read, and when (wall clock).
    var drive: [Int: Int] = [:]
    var seenAt: Double?
    /// When the engine was started for this drive (wall clock), once that is known: the start was seen, or the
    /// engine computer's run time (01 1F) told.
    var startedAt: Double?
    /// The drive's counts are in the recording as its summary line (nothing has been read with the engine
    /// running since).
    var reported = false

    /// Only for a car that does not tell how long its engine has been running: found running with no start
    /// seen (the link dropped, the app was closed), counts read this long ago at most still belong to the
    /// drive that is running.
    static let sameDriveWithin = 300.0
    /// Two readings of when the engine was started mean the same start when they are this close (the run time
    /// comes in whole seconds, a moment before or after the counters).
    static let sameStartWithin = 30.0

    struct Read: Equatable {
        /// By how much the cylinder's total went up.
        var added = 0
        /// This reading shows that the drive before is over, and its counts were not in the recording yet.
        var ended: [Int: Int]?
    }

    /// A counter was read (cylinder 0 = all of them). `running`: the engine is running right now; `started`:
    /// when it was started (wall clock), if that is known.
    ///
    /// Engine not running: the car still has the counts of its last drive, which is the drive the app has —
    /// what was read again is not counted again, however long the car stood; only what a counter has gone up
    /// by (misfires in the last seconds before the engine was switched off). A counter that is lower was reset
    /// by a start the app did not see: another drive, counted in full.
    /// Engine running: a new drive when the engine was started after the counts the app has were read.
    @discardableResult
    mutating func read(cylinder: Int, count: Int, wall: Double, running: Bool, started: Double? = nil) -> Read {
        var out = Read()
        var fresh = false
        if let last = drive[cylinder], count < last {
            fresh = true
        } else if running {
            if let st = started {
                if let d = startedAt {
                    fresh = abs(st - d) > Self.sameStartWithin
                } else if let s = seenAt {
                    fresh = st > s
                }
            } else if let s = seenAt {
                fresh = wall - s > Self.sameDriveWithin || wall < s
            }
        }
        if fresh { out.ended = newDrive() }
        if running, let st = started { startedAt = min(startedAt ?? st, st) }
        out.added = count - (drive[cylinder] ?? 0)
        drive[cylinder] = count
        seenAt = wall
        if since == nil { since = wall }
        if out.added > 0 { totals[cylinder, default: 0] += out.added }
        if running || out.added > 0 { reported = false }
        return out
    }

    /// The engine was seen starting (`wall`: when): the car's counters are at 0 again. Returns the counts of
    /// the drive before if they are not in the recording yet.
    @discardableResult
    mutating func engineStarted(at wall: Double? = nil) -> [Int: Int]? {
        let old = newDrive()
        startedAt = wall
        return old
    }

    /// The engine was seen stopping: the drive's counts for the recording, once (nil: nothing read in this
    /// drive, or already written).
    mutating func takeSummary() -> [Int: Int]? {
        guard !reported, !drive.isEmpty else { return nil }
        reported = true
        return drive
    }

    private mutating func newDrive() -> [Int: Int]? {
        let old = reported || drive.isEmpty ? nil : drive
        drive = [:]
        startedAt = nil
        reported = false
        return old
    }

    /// "cyl 3 ×2, cyl 6 ×1 (total 3)", or nil when every count is 0.
    static func text(_ counts: [Int: Int]) -> String? {
        let cyl = counts.filter { $0.key >= 1 && $0.value > 0 }.sorted { $0.key < $1.key }
            .map { "cyl \($0.key) ×\($0.value)" }
        let all = counts[0] ?? 0
        if cyl.isEmpty && all == 0 { return nil }
        return (cyl.isEmpty ? "per-cylinder counts not read yet" : cyl.joined(separator: ", ")) + (counts[0] != nil ? " (total \(all))" : "")
    }

    /// One line for the recording when a drive ends.
    static func summary(_ counts: [Int: Int], drive: String = "this drive") -> String {
        "Misfires, \(drive):" + (text(counts).map { " " + $0 } ?? " none")
    }

    /// For the About page.
    func about(day: (Double) -> String) -> String {
        guard let s = since else { return "Misfires: not read yet" }
        guard let t = Self.text(totals) else { return "Misfires: none since \(day(s))" }
        return "Misfires since \(day(s)): \(t)" + (Self.text(drive).map { "; of these, this drive \($0)" } ?? "")
    }
}
