import Foundation

func adapterTests() async {
    section("Hung adapter: Bluetooth is reconnected after several useless resets")
    do {
        let link = SimLink()
        link.stuckAt = 60
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 200
        await engine.runForever()
        let resetAt = link.resets.first
        let after = sink.raws.filter { $0.cmd == "010C0D" && $0.t > (resetAt ?? 999) + 5 && $0.data.hasPrefix("7E8") }.count
        print("  hung at 60 s, \(f1(resetAt)) s Bluetooth dropped and reconnected, then rpm read \(after) times")
        check(link.resets.count == 1, "one Bluetooth reconnect")
        check(after > 75, "reads resume after the reconnect")
    }

    section("Dashboard data that fails for a while is not slowed down")
    do {
        let link = SimLink()
        link.emu.drop = (cmd: "2182", from: 300, to: 360)
        let engine = VehicleEngine(link: link, store: nil)
        let sink = TestSink(link.clock)
        engine.setSink(sink)
        engine.stopAt = 420
        await engine.runForever()
        let period = engine.scheduler?.entry("7E1:2182")?.period
        let firstOK = sink.raws.first { $0.cmd == "2182" && $0.t > 360 && $0.data.hasPrefix("7E9") }?.t
        print("  ATF temperature 300–360 s unreadable; read again \(f1(firstOK.map { $0 - 360 })) s after it came back, interval still \(f1(period)) s")
        check(period == 10 && firstOK != nil && firstOK! - 360 <= 11, "ATF temperature keeps its 10 s interval")
    }
}
