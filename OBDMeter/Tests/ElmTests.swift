import Foundation

func elmTests() async {
    // MARK: - 5. Byte-level ELM327 link in real time

    section("ELM327 byte link (real time, 25 s)")
    FuelEconomy.wallClock = { Date().timeIntervalSince1970 }
    do {
        final class UptimeSink: RecordSink {
            var rt: [Double] = []
            func raw(ecu: String, cmd: String, data: String, ms: Int) {
                if cmd == "010C0D" && data.hasPrefix("7E8") { rt.append(ProcessInfo.processInfo.systemUptime) }
            }
            func value(_ name: String, _ value: String) {}
            func event(_ text: String) {}
            func stat(_ text: String) {}
            func info(_ name: String, _ text: String) {}
        }
        let transport = EmulatorTransport()
        let link = ELM327Link(transport: transport)
        transport.start()
        let engine = VehicleEngine(link: link, store: nil)
        let sink = UptimeSink()
        engine.setSink(sink)
        let end = link.now() + 25
        engine.stopAt = end
        await engine.runForever()
        let s = engine.state
        let last10 = Double(sink.rt.filter { $0 > end - 10 }.count) / 10
        print("  rpm \(f1(s.rpm?.value)), last 10 s real-time reads \(f1(last10)) times/s, adapter \(s.adapter ?? "—")")
        check(s.rpm != nil && s.gearText != nil, "values over the byte link")
        check(last10 >= 0.9, "rpm + speed once a second over the byte link")

        // Listening without a filter over the same byte link. Busy bus: the adapter stops by itself again and again.
        engine.stopAt = nil   // the run above has ended; a listen gives up when the engine is stopped
        transport.emulator.broadcast = [0x0B4, 0x2C4]
        transport.emulator.broadcastHz = 100
        _ = await engine.at("ATCAF0")
        let busy = await engine.listen(seconds: 0.6)
        print("  listen (with traffic): \(busy.bursts) runs, \(busy.frames) frames, buffer full \(busy.overflows) times")
        check(busy.bursts >= 4 && busy.overflows == busy.bursts && busy.frames == busy.bursts * 13 && busy.completed,
              "busy bus over the byte link: restarted after every overflow, nothing glued to the next command")
        check(Set(busy.ids.keys) == [0x0B4, 0x2C4], "busy bus over the byte link: IDs heard")
        // One ID at a time: the adapter keeps up, the listen runs until the link interrupts it.
        transport.emulator.broadcastHz = 50
        _ = await engine.at("ATCF2C4")
        _ = await engine.at("ATCM7FF")
        let one = await engine.listen(seconds: 0.5, maxBursts: 6, name: "ATMA-2C4")
        print("  listen (single ID): \(one.frames) frames, \(f1(one.seconds)) s")
        check(one.bursts == 1 && one.overflows == 0 && Set(one.ids.keys) == [0x2C4] && (22...28).contains(one.frames) && one.completed,
              "one ID over the byte link: a steady stream, interrupted when the time is up")
        _ = await engine.at("ATCF000")
        _ = await engine.at("ATCM000")
        // Silent plug, longer than one slice: interrupted, re-synchronised, listened again.
        transport.emulator.broadcast = []
        let quiet = await engine.listen(seconds: 2.6)
        check(quiet.frames == 0 && quiet.bursts == 2 && quiet.completed, "silent plug over the byte link (\(quiet.bursts) slices)")
        let back = await engine.at("ATCAF1")
        check(back && transport.emulator.formatting, "adapter answers normally after the listens")
    }
}
