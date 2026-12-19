import Foundation

/// Fallback when the ECU does not answer 7E0 21 85: gear from rpm ÷ speed.
/// U660E ratios are fixed; the overall factor K (final drive × tyre size) is self-calibrated from driving:
/// every sample votes for K = (rpm/speed)/ratio(g) for all six gears; the true K collects votes from every sample.
struct GearEstimator: Codable {
    static let ratios: [Double] = [3.300, 1.900, 1.420, 1.000, 0.713, 0.608]
    /// rpm per km/h at ratio 1.0, from a 3.685 final drive and 215/55R17 tyres; replaced by calibration.
    static let defaultK = 29.25
    static let bins = 120
    static let lo = log(defaultK * 0.75)
    static let hi = log(defaultK * 1.3)

    var k = GearEstimator.defaultK
    var calibrated = false
    var samples = 0
    var hist = [Int](repeating: 0, count: GearEstimator.bins)

    mutating func observe(rpm: Double, speed: Double) {
        guard speed >= 20, rpm >= 700 else { return }
        let r = rpm / speed
        for g in Self.ratios {
            let lk = log(r / g)
            guard lk >= Self.lo, lk < Self.hi else { continue }
            let b = Int((lk - Self.lo) / (Self.hi - Self.lo) * Double(Self.bins))
            if b >= 0 && b < Self.bins { hist[b] += 1 }
        }
        samples += 1
        if samples >= 300 && samples % 50 == 0 { recalibrate() }
    }

    mutating func recalibrate() {
        var best = 0
        var bestV = -1
        for i in 0..<Self.bins {
            var s = 0
            for j in max(0, i - 2)...min(Self.bins - 1, i + 2) { s += hist[j] }
            if s > bestV { bestV = s; best = i }
        }
        if Double(bestV) >= Double(samples) * 0.3 {
            k = exp(Self.lo + (Double(best) + 0.5) / Double(Self.bins) * (Self.hi - Self.lo))
            calibrated = true
        }
    }

    func estimate(rpm: Double, speed: Double) -> Int? {
        guard speed >= 8, rpm > 0 else { return nil }
        let r = rpm / speed
        var best = 0
        var err = Double.infinity
        for (i, g) in Self.ratios.enumerated() {
            let e = abs(log(r / (k * g)))
            if e < err { err = e; best = i }
        }
        return err < 0.07 ? best + 1 : nil
    }
}

struct LockupDetector {
    static let maxSlip = 60.0
    static let releaseSlip = 100.0
    static let minSpeed = 40.0
    static let minGear = 4

    private(set) var locked = false
    private(set) var slip: Double?
    private var hits = 0

    mutating func update(turbine: Double, engineRPM: Double?, speed: Double?, gear: Int?) -> Bool {
        guard let rpm = engineRPM, let v = speed, let g = gear, turbine > 0 else {
            slip = nil
            release()
            return false
        }
        let s = rpm - turbine
        slip = s
        guard v >= Self.minSpeed, g >= Self.minGear else {
            release()
            return false
        }
        if abs(s) <= Self.maxSlip {
            hits += 1
            if hits >= 2 { locked = true }
        } else if abs(s) > Self.releaseSlip {
            release()
        } else {
            hits = 0
        }
        return locked
    }

    private mutating func release() {
        locked = false
        hits = 0
    }
}
