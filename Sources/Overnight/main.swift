import AppKit
import OvernightCore

let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
let data = home + "/Library/Application Support/dev.local.overnight"

if CommandLine.arguments.contains("--probe") {
    probe()
    exit(0)
}

// Before anything else, so a second copy touches nothing on its way out.
try? FileManager.default.createDirectory(atPath: data, withIntermediateDirectories: true)
guard Instance.claim(data) else { exit(0) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = Controller(home: home, data: data)
app.delegate = controller
app.run()

/// One set of readings as JSON, for bug reports. Changes nothing.
func probe() {
    let power = Mac.power(), disk = Mac.disk()
    let connections = Connections(home: home, bundledHook: "")
    var o: [String: Any] = [
        "on_ac": power.onAC, "sleep_disabled": Mac.sleepDisabled(), "thermal": ProcessInfo.processInfo.thermalState.rawValue,
        "disk_free": disk.free, "disk_total": disk.total,
        "agents": Dictionary(uniqueKeysWithValues: Agent.allCases.map { ($0.rawValue, "\(connections.status($0))") }),
        "claude_working": Running.claude(connections.claudeFolder).working.count,
        "messages": (try? FileManager.default.contentsOfDirectory(atPath: connections.inbox))?.count ?? 0,
    ]
    o["battery"] = power.percent
    o["lid_closed"] = Mac.lidClosed()
    if let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) { print(String(decoding: d, as: UTF8.self)) }
}
