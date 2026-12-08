import CoreGraphics
import CoreText
import Foundation
import Metal

/// Headless video export: runs each gait in turn and pipes the frames to ffmpeg as an
/// H.264 file ready for upload (yuv420p, BT.709, faststart).
///
/// The physics keeps its own 30.3 Hz clock (h = 0.033 s); frames are drawn at `fps` with the
/// body and the muscle commands interpolated between the two neighbouring physics steps, so
/// the motion is smooth at 60 fps and the simulation is exactly the one the app runs.
struct VideoOptions {
    var path = "video/algovivo3d-4k.mp4"
    var width = 3840
    var height = 2160
    var fps = 60
    var secondsPerGait = 12.0      // including the 1 s settle
    var gaitOrder: [Int] = Array(gaits.indices)
    var crf = 16
    var ffmpeg = "/opt/homebrew/bin/ffmpeg"
}

func renderVideo(device: MTLDevice, options o: VideoOptions, camera start: OrbitCamera,
                 xray: Bool, muscles: Bool, mesh: Bool) throws {
    let renderer = try Renderer(device: device)
    renderer.xray = xray; renderer.showMuscles = muscles; renderer.showWireframe = mesh

    let url = URL(fileURLWithPath: o.path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let ff = Process()
    ff.executableURL = URL(fileURLWithPath: o.ffmpeg)
    ff.arguments = ["-y", "-hide_banner", "-loglevel", "error",
                    "-f", "rawvideo", "-pix_fmt", "rgba", "-s", "\(o.width)x\(o.height)", "-r", "\(o.fps)", "-i", "-",
                    "-c:v", "libx264", "-preset", "slow", "-crf", "\(o.crf)", "-profile:v", "high",
                    "-pix_fmt", "yuv420p", "-g", "\(o.fps / 2)", "-bf", "2",
                    "-vf", "scale=out_color_matrix=bt709:out_range=tv",
                    "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
                    "-movflags", "+faststart", o.path]
    let pipe = Pipe()
    ff.standardInput = pipe
    try ff.run()
    let out = pipe.fileHandleForWriting

    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: o.width, height: o.height, bitsPerComponent: 8, bytesPerRow: o.width * 4,
                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
        throw NSError(domain: "algovivo3d", code: 3, userInfo: [NSLocalizedDescriptionKey: "no bitmap context"])
    }
    let scale = CGFloat(o.height) / 1080
    let framesPerGait = Int((o.secondsPerGait * Double(o.fps)).rounded())
    let total = framesPerGait * o.gaitOrder.count
    let t0 = Date()
    var frame = 0

    for g in o.gaitOrder {
        let demo = Demo(gaitIndex: g)
        renderer.setCreature(demo.creature)
        var camera = start
        let c0 = demo.system.centroid()
        camera.target = SIMD3(c0.x, max(0.3, c0.y), c0.z)
        var prevPos = demo.system.pos, prevA = demo.system.a
        var stepped = 0.0                                   // simulated time after the last step

        for k in 0..<framesPerGait {
            let t = Double(k) / Double(o.fps)
            while stepped < t {
                prevPos = demo.system.pos; prevA = demo.system.a
                demo.step()
                stepped += demo.system.h
            }
            // interpolate between the step before and the step after t
            let h = demo.system.h
            let w = Float(k == 0 ? 1 : max(0, min(1, 1 - (stepped - t) / h)))
            let curPos = demo.system.pos, curA = demo.system.a
            if k > 0 {
                for i in curPos.indices { demo.system.pos[i] = prevPos[i] + (curPos[i] - prevPos[i]) * w }
                for i in curA.indices { demo.system.a[i] = prevA[i] + (curA[i] - prevA[i]) * w }
            }
            let c = demo.system.centroid()
            camera.lookAtSmooth(SIMD3(c.x, max(0.3, c.y), c.z), frames: 60 / Double(o.fps))
            camera.yaw = start.yaw + 0.035 * t                // a slow drift around the body
            let img = renderer.renderImage(system: demo.system, camera: camera, aMin: demo.cpg.params.aMin,
                                           width: o.width, height: o.height)
            let walked = demo.distance, walkTime = max(0, t - Demo.settleTime)
            demo.system.pos = curPos; demo.system.a = curA
            guard let img else { throw NSError(domain: "algovivo3d", code: 4, userInfo: [NSLocalizedDescriptionKey: "render failed"]) }

            ctx.draw(img, in: CGRect(x: 0, y: 0, width: o.width, height: o.height))
            drawCaption(ctx, scale: scale, gait: gaits[g].name, walked: walked, walkTime: walkTime,
                        alpha: CGFloat(min(1, t / 0.6)))
            // fade in and out of each gait
            let edge = min(t, o.secondsPerGait - t - 1 / Double(o.fps))
            if edge < 0.4 {
                ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: CGFloat(1 - max(0, edge) / 0.4)))
                ctx.fill(CGRect(x: 0, y: 0, width: o.width, height: o.height))
            }
            let data = Data(bytesNoCopy: ctx.data!, count: o.width * o.height * 4, deallocator: .none)
            try out.write(contentsOf: data)

            frame += 1
            if frame % (o.fps * 2) == 0 || frame == total {
                let el = Date().timeIntervalSince(t0)
                print(String(format: "frame %d/%d  %@ %.1f m  %.0f s elapsed, %.0f s left", frame, total, gaits[g].name,
                             walked, el, el / Double(frame) * Double(total - frame)))
            }
        }
    }
    try out.close()
    ff.waitUntilExit()
    guard ff.terminationStatus == 0 else {
        throw NSError(domain: "algovivo3d", code: 5, userInfo: [NSLocalizedDescriptionKey: "ffmpeg exited \(ff.terminationStatus)"])
    }
    print("wrote \(o.path): \(total) frames, \(o.width)x\(o.height) at \(o.fps) fps")
}

private func drawCaption(_ ctx: CGContext, scale: CGFloat, gait: String, walked: Double, walkTime: Double, alpha: CGFloat) {
    func line(_ s: String, size: CGFloat, weight: CGFloat, white: CGFloat, x: CGFloat, y: CGFloat) {
        let font = CTFontCreateWithName((weight > 0 ? "HelveticaNeue-Medium" : "HelveticaNeue") as CFString, size * scale, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: white, alpha: alpha),
        ]
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        ctx.textPosition = CGPoint(x: x * scale, y: y * scale)
        CTLineDraw(l, ctx)
    }
    // CoreGraphics' origin is bottom left
    line("algovivo3d", size: 30, weight: 1, white: 0.92, x: 64, y: 1080 - 84)
    line("240 tetrahedra · 48 muscles · backward Euler", size: 18, weight: 0, white: 0.6, x: 64, y: 1080 - 116)
    line("gait: \(gait)", size: 26, weight: 1, white: 0.92, x: 64, y: 96)
    line(String(format: "%.2f m in %.1f s", walked, walkTime), size: 20, weight: 0, white: 0.65, x: 64, y: 62)
}
