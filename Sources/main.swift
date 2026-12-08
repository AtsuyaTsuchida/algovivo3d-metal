import Foundation
import Metal

setvbuf(stdout, nil, _IOLBF, 0)

let usage = """
Algovivo3D [options]
  (no command)              open the window
  --self-test               compare the physics with the JavaScript original (Tests/reference.json)
  --shot STEP:PATH[,...]    render PNGs after that many physics steps (headless)
  --ui-shot PATH            drive the panel controls offscreen, check them, render window to PNG
  --bench [STEPS]           time the physics (default 600 steps)
  --gait NAME               \(gaits.map(\.name).joined(separator: " | "))
  --width W --height H      size of --shot images in pixels (default 1600x1000)
  --yaw Y --pitch P --distance D   camera for --shot
  --no-xray --no-muscles --no-mesh
  --video PATH              headless video of every gait in turn (default 3840x2160, 60 fps, H.264)
  --fps N --seconds S --gaits a,b,...   frame rate, seconds per gait, which gaits for --video
"""

func fail(_ s: String) -> Never {
    FileHandle.standardError.write("error: \(s)\n".data(using: .utf8)!)
    exit(1)
}

var argv = Array(CommandLine.arguments.dropFirst())
var gaitIndex = 0
var shots: [(Int, String)] = []
var uiShot: String? = nil
var video: VideoOptions? = nil
var videoOpts = VideoOptions()
var sizeGiven = false
var bench: Int? = nil
var width = 1600, height = 1000
var camera = OrbitCamera()
var xray = true, muscles = true, mesh = true
var i = 0
func value() -> String {
    i += 1
    guard i < argv.count else { fail("missing value for \(argv[i - 1])") }
    return argv[i]
}
func number(_ s: String) -> Double {
    guard let v = Double(s) else { fail("not a number: \(s)") }
    return v
}
while i < argv.count {
    let a = argv[i]
    switch a {
    case "--self-test": exit(runSelfTest() ? 0 : 1)
    case "--gait":
        let name = value()
        guard let g = gaits.firstIndex(where: { $0.name == name }) else { fail("unknown gait \(name)") }
        gaitIndex = g
    case "--shot":
        for part in value().split(separator: ",") {
            let kv = part.split(separator: ":", maxSplits: 1)
            guard kv.count == 2, let s = Int(kv[0]) else { fail("bad --shot \(part)") }
            shots.append((s, String(kv[1])))
        }
    case "--ui-shot": uiShot = value()
    case "--bench":
        if i + 1 < argv.count, let v = Int(argv[i + 1]) { bench = v; i += 1 } else { bench = 600 }
    case "--width": width = Int(number(value())); sizeGiven = true
    case "--height": height = Int(number(value())); sizeGiven = true
    case "--video": videoOpts.path = value(); video = videoOpts
    case "--fps": videoOpts.fps = Int(number(value()))
    case "--seconds": videoOpts.secondsPerGait = number(value())
    case "--gaits":
        videoOpts.gaitOrder = value().split(separator: ",").map { n in
            guard let g = gaits.firstIndex(where: { $0.name == n }) else { fail("unknown gait \(n)") }
            return g
        }
    case "--yaw": camera.yaw = number(value())
    case "--pitch": camera.pitch = number(value())
    case "--distance": camera.distance = number(value())
    case "--no-xray": xray = false
    case "--no-muscles": muscles = false
    case "--no-mesh": mesh = false
    case "-h", "--help": print(usage); exit(0)
    default:
        // ignore AppKit / Xcode launch arguments such as -NSDocumentRevisionsDebugMode YES
        if a.hasPrefix("-NS") || a.hasPrefix("-Apple") { i += 1 } else { fail("unknown option \(a)\n\(usage)") }
    }
    i += 1
}

if let steps = bench {
    let demo = Demo(gaitIndex: gaitIndex)
    for _ in 0..<Int(Demo.settleTime / demo.system.h) + 1 { demo.step() }
    var iters = 0
    let t0 = DispatchTime.now().uptimeNanoseconds
    for _ in 0..<steps { demo.step(); iters += demo.system.lastOptimIters }
    let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6 / Double(steps)
    print(String(format: "%@: %.3f ms/step, %.0f steps/s (real time needs %.0f), mean %.1f optimizer iterations, walked %.2f m in %.1f s",
                 gaits[gaitIndex].name, ms, 1000 / ms, 1 / demo.system.h, Double(iters) / Double(steps), demo.distance, demo.walkTime))
    exit(0)
}

guard let device = MTLCreateSystemDefaultDevice() else { fail("no Metal device") }

if video != nil {
    var o = videoOpts
    if sizeGiven { o.width = width; o.height = height }
    do { try renderVideo(device: device, options: o, camera: camera, xray: xray, muscles: muscles, mesh: mesh) }
    catch { fail("\(error)") }
    exit(0)
}

if !shots.isEmpty {
    do {
        let renderer = try Renderer(device: device)
        renderer.xray = xray; renderer.showMuscles = muscles; renderer.showWireframe = mesh
        let demo = Demo(gaitIndex: gaitIndex)
        renderer.setCreature(demo.creature)
        var done = 0
        for (step, path) in shots.sorted(by: { $0.0 < $1.0 }) {
            while done < step { demo.step(); done += 1 }
            let c = demo.system.centroid()
            camera.target = SIMD3(c.x, max(0.3, c.y), c.z)
            guard let img = renderer.renderImage(system: demo.system, camera: camera, aMin: demo.cpg.params.aMin,
                                                 width: width, height: height) else { fail("render failed") }
            try writePNG(img, to: path)
            print(String(format: "step %d (walk %.1f s, %.2f m): wrote %@", step, demo.walkTime, demo.distance, path))
        }
    } catch { fail("\(error)") }
    exit(0)
}

do {
    try runApp(device: device, gaitIndex: gaitIndex, uiShot: uiShot)
} catch {
    fail("\(error)")
}
