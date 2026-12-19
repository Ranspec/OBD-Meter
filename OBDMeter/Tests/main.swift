// Core logic tests. Build and run on the Mac (no iPhone needed):
//   sh Tests/run.sh                 all groups, in this order
//   sh Tests/run.sh island fuel     only those groups
//   sh Tests/run.sh --list          print the group names
// Each group lives in Tests/<Name>Tests.swift; shared helpers are in Tests/Support.swift.
import Foundation

setvbuf(stdout, nil, _IONBF, 0)

let allGroups: [(name: String, run: () async -> Void)] = [
    ("decode", decodeTests),
    ("daily", dailyTests),
    ("schedule", scheduleTests),
    ("scan", scanTests),
    ("gear", gearTests),
    ("link", linkTests),
    ("start", startTests),
    ("misfire", misfireTests),
    ("adapter", adapterTests),
    ("record", recordTests),
    ("fuel", fuelTests),
    ("island", islandTests),
    ("elm", elmTests),
]

let wanted = Array(CommandLine.arguments.dropFirst())
if wanted == ["--list"] {
    for g in allGroups { print(g.name) }
    exit(0)
}
let known = Set(allGroups.map(\.name))
let unknown = wanted.filter { !known.contains($0) }
if !unknown.isEmpty {
    FileHandle.standardError.write(Data("unknown group: \(unknown.joined(separator: ", "))\nvalid groups: \(allGroups.map(\.name).joined(separator: ", ")) (or --list)\n".utf8))
    exit(2)
}

// Global setup shared by every group, so that a group run alone starts from the same state as in the full run.
PlanBuilder.focus = .all     // the tests below are for the full plan; the daily plan has its own sections
try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

for g in allGroups where wanted.isEmpty || wanted.contains(g.name) {
    await g.run()
}

try? FileManager.default.removeItem(at: tmp)
print("\n\(checks - failures)/\(checks) checks passed" + (failures == 0 ? "" : " — \(failures) FAILED"))
exit(failures == 0 ? 0 : 1)
