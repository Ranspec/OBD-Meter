import Foundation

/// The car's misfire counters (service 06, A1–A7), added up over the drives: the car keeps a count only until
/// the next engine start.
extension VehicleEngine {
    static func misfireID(_ mid: UInt8) -> String { PollItem(.engine, "06" + Hex.h2(mid), .s60).id }

    /// A misfire counter was read. The car keeps the count only until the next engine start, so the app adds
    /// the drives up. When the count for all cylinders has gone up (read every 10 s), each cylinder's counter is
    /// read right away instead of within the minute: which cylinder it was is then known before the engine can
    /// be switched off.
    ///
    /// Whether a count belongs to the drive the app already has or to a new one is told by when the engine was
    /// started. Found running with that not known yet (the app was opened, or the car answers again, in
    /// mid-drive), the run time is asked for and the counters are counted with their next read.
    func countMisfires(cylinder: Int, count: Int, _ sched: Scheduler) {
        let now = link.now()
        let running = engineRunning(now)
        if running, engineStartWall == nil, !runTimeIDs.isEmpty, !runTimeGivenUp {
            if let since = misfireHeldSince, now - since > Self.runTimeWait {
                runTimeGivenUp = true
            } else {
                if misfireHeldSince == nil { misfireHeldSince = now }
                sched.bringForward(runTimeIDs, now: now)
                return
            }
        }
        misfireHeldSince = nil
        let r = misfires.read(cylinder: cylinder, count: count, wall: FuelEconomy.wallClock(), running: running,
                              started: running ? engineStartWall : nil)
        if let old = r.ended { sink?.event(MisfireLog.summary(old, drive: "previous drive")) }
        if cylinder == 0, r.added > 0 {
            let cylinders = mode06.filter { Catalog.misfireMIDs.contains($0) && $0 != Catalog.misfireAllMID }
            sched.bringForward(cylinders.sorted().map(Self.misfireID), now: now)
        }
        state.misfires = misfires
        if r.added > 0 || r.ended != nil || now - lastMisfireSave >= 60 { saveMisfires() }
    }

    /// How long the misfire counters wait for the run time before they are counted without it.
    static let runTimeWait = 45.0

    /// The engine computer's run time was read: when the engine was started. The first time in a drive, the
    /// misfire counters that waited for it are read again now.
    func engineRunTime(_ seconds: Double, _ sched: Scheduler) {
        let now = link.now()
        // 0: standing, or within the first second. 65535: the counter is full (18 h), no longer a time.
        guard engineRunning(now), seconds > 0, seconds < 65535 else { return }
        let started = FuelEconomy.wallClock() - seconds
        if let known = engineStartWall, abs(known - started) <= MisfireLog.sameStartWithin {
            engineStartWall = min(known, started)
            return
        }
        engineStartWall = started
        if misfireHeldSince != nil { sched.bringForward([Self.misfireID(Catalog.misfireAllMID)], now: now) }
    }

    /// The car stopped answering (ignition off): this drive's counts as one line in the recording.
    func misfireDriveEnded() {
        guard let counts = misfires.takeSummary() else { return }
        sink?.event(MisfireLog.summary(counts))
        saveMisfires()
    }

    func saveMisfires() {
        state.misfires = misfires
        lastMisfireSave = link.now()
        store?.saveMisfires(misfires)
    }
}
