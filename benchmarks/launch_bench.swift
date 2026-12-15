import CoreGraphics
import Foundation

func measureProcessWindowOrReadyMs(executablePath: String, isolatedHome: String) -> (ms: Double, gotWindow: Bool)? {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executablePath)
    var env = ProcessInfo.processInfo.environment
    env["HOME"] = isolatedHome
    env["CFFIXED_USER_HOME"] = isolatedHome
    env["IRIDESCENCE_QA_CACHE_DIR"] = isolatedHome + "/cache"
    proc.environment = env
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice

    let t0 = DispatchTime.now().uptimeNanoseconds
    do { try proc.run() } catch { return nil }
    let pid = proc.processIdentifier

    var found = false
    let deadline = t0 + 3_000_000_000
    while DispatchTime.now().uptimeNanoseconds < deadline {
        if let infoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] {
            for w in infoList {
                if let ownerPid = w[kCGWindowOwnerPID as String] as? Int32, ownerPid == pid,
                   let layer = w[kCGWindowLayer as String] as? Int, layer == 0,
                   let bounds = w[kCGWindowBounds as String] as? [String: Any],
                   let height = bounds["Height"] as? Double, height > 200 {
                    found = true
                    break
                }
            }
        }
        if found { break }
        usleep(2000)
    }
    let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
    proc.terminate()
    let exitDeadline = DispatchTime.now().uptimeNanoseconds + 1_500_000_000
    while proc.isRunning && DispatchTime.now().uptimeNanoseconds < exitDeadline {
        usleep(5000)
    }
    if proc.isRunning { kill(pid, SIGKILL) }
    return (elapsedMs, found)
}

func measureProcessExitMs(executablePath: String, isolatedHome: String, extraEnv: [String: String]) -> Double? {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executablePath)
    var env = ProcessInfo.processInfo.environment
    env["HOME"] = isolatedHome
    env["CFFIXED_USER_HOME"] = isolatedHome
    env["IRIDESCENCE_QA_CACHE_DIR"] = isolatedHome + "/cache"
    for (k, v) in extraEnv { env[k] = v }
    proc.environment = env
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice

    let t0 = DispatchTime.now().uptimeNanoseconds
    do { try proc.run() } catch { return nil }
    proc.waitUntilExit()
    return Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
}

func summarize(_ name: String, _ xs: [Double]) -> [String: Any] {
    let s = xs.sorted()
    let median = s.isEmpty ? 0 : (s.count % 2 == 0 ? 0.5 * (s[s.count / 2 - 1] + s[s.count / 2]) : s[s.count / 2])
    let mean = s.isEmpty ? 0 : s.reduce(0, +) / Double(s.count)
    let p95 = s.isEmpty ? 0 : s[min(s.count - 1, Int(Double(s.count - 1) * 0.95))]
    return ["name": name, "samples_ms": xs, "min_ms": s.first ?? 0, "median_ms": median, "mean_ms": mean, "p95_ms": p95, "max_ms": s.last ?? 0]
}

guard CommandLine.arguments.count >= 5 else {
    fputs("Usage: launch_bench <baseline_app> <extreme_app> <out_json> <out_csv>\n", stderr)
    exit(2)
}

let baseBin = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Contents/MacOS/Iridescence").path
let extBin = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("Contents/MacOS/Iridescence").path
let outJSON = CommandLine.arguments[3]
let outCSV = CommandLine.arguments[4]

let rootTmp = FileManager.default.temporaryDirectory.appendingPathComponent("ir_launch_\(UUID().uuidString)")
try? FileManager.default.createDirectory(at: rootTmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: rootTmp) }

func makeHome(_ tag: String) -> String {
    let h = rootTmp.appendingPathComponent(tag)
    try? FileManager.default.createDirectory(at: h.appendingPathComponent("cache"), withIntermediateDirectories: true)
    return h.path
}

var baseFresh: [Double] = []
var extFresh: [Double] = []
for r in 0..<5 {
    if let res = measureProcessWindowOrReadyMs(executablePath: baseBin, isolatedHome: makeHome("base_fresh_\(r)")), res.gotWindow {
        baseFresh.append(res.ms)
    }
    usleep(100_000)
    if let res = measureProcessWindowOrReadyMs(executablePath: extBin, isolatedHome: makeHome("ext_fresh_\(r)")), res.gotWindow {
        extFresh.append(res.ms)
    }
    usleep(100_000)
}

let warmBaseHome = makeHome("base_warm")
let warmExtHome = makeHome("ext_warm")
_ = measureProcessWindowOrReadyMs(executablePath: baseBin, isolatedHome: warmBaseHome)
_ = measureProcessWindowOrReadyMs(executablePath: extBin, isolatedHome: warmExtHome)

var baseWarm: [Double] = []
var extWarm: [Double] = []
for _ in 0..<5 {
    if let res = measureProcessWindowOrReadyMs(executablePath: baseBin, isolatedHome: warmBaseHome), res.gotWindow {
        baseWarm.append(res.ms)
    }
    usleep(80_000)
    if let res = measureProcessWindowOrReadyMs(executablePath: extBin, isolatedHome: warmExtHome), res.gotWindow {
        extWarm.append(res.ms)
    }
    usleep(80_000)
}

var extHookFresh: [Double] = []
var extHookWarm: [Double] = []
for r in 0..<5 {
    if let ms = measureProcessExitMs(executablePath: extBin, isolatedHome: makeHome("hook_fresh_\(r)"), extraEnv: ["IRIDESCENCE_LAUNCH_BENCH_EXIT": "1"]) {
        extHookFresh.append(ms)
    }
    if let ms = measureProcessExitMs(executablePath: extBin, isolatedHome: warmExtHome, extraEnv: ["IRIDESCENCE_LAUNCH_BENCH_EXIT": "1"]) {
        extHookWarm.append(ms)
    }
}

let metrics = [
    summarize("baseline_first_window_fresh_home", baseFresh),
    summarize("extreme_first_window_fresh_home", extFresh),
    summarize("baseline_first_window_warm_home", baseWarm),
    summarize("extreme_first_window_warm_home", extWarm),
    summarize("extreme_finish_launching_fresh", extHookFresh),
    summarize("extreme_finish_launching_warm", extHookWarm)
]

for m in metrics {
    let label = (m["name"] as! String).padding(toLength: 34, withPad: " ", startingAt: 0)
    print(String(format: "%@ n=%d median=%.2f ms  mean=%.2f ms  p95=%.2f ms",
                 label, (m["samples_ms"] as! [Double]).count,
                 m["median_ms"] as! Double, m["mean_ms"] as! Double, m["p95_ms"] as! Double))
}

if let data = try? JSONSerialization.data(withJSONObject: ["results": metrics], options: [.prettyPrinted, .sortedKeys]) {
    try? data.write(to: URL(fileURLWithPath: outJSON))
}
var csv = "name,min_ms,median_ms,mean_ms,p95_ms,max_ms\n"
for m in metrics {
    csv += String(format: "%@,%.3f,%.3f,%.3f,%.3f,%.3f\n",
                  m["name"] as! String, m["min_ms"] as! Double, m["median_ms"] as! Double,
                  m["mean_ms"] as! Double, m["p95_ms"] as! Double, m["max_ms"] as! Double)
}
try? csv.write(toFile: outCSV, atomically: true, encoding: .utf8)
