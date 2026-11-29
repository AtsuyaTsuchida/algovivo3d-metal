import AppKit
import MetalKit
import simd

private let accent = NSColor(srgbRed: 1.0, green: 0.353, blue: 0.373, alpha: 1)     // #ff5a5f
private let dim = NSColor(srgbRed: 0.545, green: 0.565, blue: 0.627, alpha: 1)      // #8b90a0
private let fg = NSColor(srgbRed: 0.906, green: 0.914, blue: 0.933, alpha: 1)       // #e7e9ee

// MARK: - Metal view and input

final class CreatureView: MTKView {
    weak var controller: AppController?
    private var orbiting = false

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let c = controller else { return }
        let p = point(e)
        orbiting = !c.beginGrab(at: p, viewSize: bounds.size)
    }

    override func mouseDragged(with e: NSEvent) {
        guard let c = controller else { return }
        if orbiting { c.camera.orbit(dx: Double(e.deltaX), dy: Double(e.deltaY)) }
        else { c.moveGrab(to: point(e), viewSize: bounds.size) }
    }

    override func mouseUp(with e: NSEvent) {
        controller?.demo.system.grab = nil
        orbiting = false
    }

    override func scrollWheel(with e: NSEvent) {
        let d = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY * 4 : e.scrollingDeltaY * 40
        controller?.camera.zoom(-Double(d))
    }

    override func magnify(with e: NSEvent) {
        guard let c = controller else { return }
        c.camera.distance = min(max(c.camera.distance / (1 + Double(e.magnification)), 1.2), 20)
    }

    override func keyDown(with e: NSEvent) {
        if !(controller?.key(e.charactersIgnoringModifiers ?? "") ?? false) { super.keyDown(with: e) }
    }
}

// MARK: - the panel

/// The floating panel of the web demo: drawn by hand (not a layer background) so that
/// cacheDisplay captures it in --ui-shot exactly as it looks on screen.
final class PanelView: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        NSColor(srgbRed: 20 / 255, green: 22 / 255, blue: 28 / 255, alpha: 0.82).setFill()
        path.fill()
        NSColor(white: 1, alpha: 0.09).setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

final class ActionTarget: NSObject {
    let f: (Any) -> Void
    init(_ f: @escaping (Any) -> Void) { self.f = f }
    @objc func fire(_ sender: Any) { f(sender) }
}

private func label(_ s: String, size: CGFloat = 11, color: NSColor = dim, weight: NSFont.Weight = .regular) -> NSTextField {
    let l = NSTextField(labelWithString: s)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    return l
}

private func valueLabel(_ s: String) -> NSTextField {
    let l = NSTextField(labelWithString: s)
    l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    l.textColor = fg
    l.alignment = .right
    return l
}

/// A label on the left, a value on the right.
private func pairRow(_ left: NSView, _ right: NSView) -> NSStackView {
    let s = NSStackView(views: [left, NSView(), right])
    s.orientation = .horizontal
    s.distribution = .fill
    s.spacing = 4
    left.setContentHuggingPriority(.required, for: .horizontal)
    right.setContentHuggingPriority(.required, for: .horizontal)
    return s
}

// MARK: - window controller

final class AppController: NSObject, NSApplicationDelegate, MTKViewDelegate {
    let renderer: Renderer
    let demo: Demo
    var camera = OrbitCamera()
    let window: NSWindow
    let view: CreatureView
    let panel = PanelView()
    private var targets: [ActionTarget] = []
    private var lastTime: CFTimeInterval?

    // controls
    private(set) var playButton: NSButton!
    private(set) var resetButton: NSButton!
    private(set) var gaitPopup: NSPopUpButton!
    private(set) var freqSlider: NSSlider!
    private(set) var speedSlider: NSSlider!
    private(set) var checks: [String: NSButton] = [:]
    private var freqOut: NSTextField!
    private var speedOut: NSTextField!
    private var stats: [String: NSTextField] = [:]

    init(renderer: Renderer, gaitIndex: Int) {
        self.renderer = renderer
        demo = Demo(gaitIndex: gaitIndex)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        view = CreatureView(frame: window.contentLayoutRect, device: renderer.device)
        super.init()
        window.title = "algovivo3d"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(srgbRed: 0.055, green: 0.06, blue: 0.075, alpha: 1)
        window.minSize = NSSize(width: 640, height: 480)

        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        view.sampleCount = Renderer.sampleCount
        view.clearColor = renderer.clearColor
        view.preferredFramesPerSecond = 60
        view.delegate = self
        view.controller = self
        view.autoresizingMask = [.width, .height]
        window.contentView = view

        buildPanel()
        renderer.setCreature(demo.creature)
        camera.target = demo.system.centroid()
        syncOutputs()
    }

    private func target(_ f: @escaping (Any) -> Void) -> ActionTarget {
        let t = ActionTarget(f)
        targets.append(t)
        return t
    }

    private func buildPanel() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 12, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(stack)
        panel.translatesAutoresizingMaskIntoConstraints = true
        panel.appearance = NSAppearance(named: .darkAqua)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            stack.topAnchor.constraint(equalTo: panel.topAnchor),
            stack.widthAnchor.constraint(equalToConstant: 272),
        ])
        func fill(_ v: NSView, after spacing: CGFloat? = nil) {
            stack.addArrangedSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
            if let spacing { stack.setCustomSpacing(spacing, after: v) }
        }

        // title
        let title = NSMutableAttributedString(string: "algovivo", attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: fg])
        title.append(NSAttributedString(string: "3d", attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: accent]))
        let titleLabel = NSTextField(labelWithAttributedString: title)
        fill(titleLabel, after: 2)
        let sub = NSTextField(wrappingLabelWithString: "neo-Hookean tetrahedra, muscles, backward Euler by energy minimization")
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = dim
        fill(sub, after: 12)

        // play / reset
        playButton = NSButton(title: "pause", target: target { [unowned self] _ in togglePlay() }, action: #selector(ActionTarget.fire(_:)))
        resetButton = NSButton(title: "reset", target: target { [unowned self] _ in reset() }, action: #selector(ActionTarget.fire(_:)))
        let buttons = NSStackView(views: [playButton, resetButton])
        buttons.distribution = .fillEqually
        buttons.spacing = 8
        for b in [playButton!, resetButton!] { b.bezelStyle = .rounded; b.controlSize = .regular }
        fill(buttons, after: 12)

        // gait
        fill(label("gait"), after: 3)
        gaitPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        gaitPopup.addItems(withTitles: gaits.map(\.name))
        gaitPopup.selectItem(at: demo.gaitIndex)
        gaitPopup.target = target { [unowned self] _ in
            demo.selectGait(gaitPopup.indexOfSelectedItem)
            freqSlider.doubleValue = demo.frequency
            syncOutputs()
        }
        gaitPopup.action = #selector(ActionTarget.fire(_:))
        fill(gaitPopup, after: 10)

        // frequency, speed
        freqOut = valueLabel("")
        fill(pairRow(label("frequency"), freqOut), after: 0)
        freqSlider = NSSlider(value: demo.frequency, minValue: 0.2, maxValue: 3, target: target { [unowned self] _ in
            demo.frequency = freqSlider.doubleValue
            syncOutputs()
        }, action: #selector(ActionTarget.fire(_:)))
        freqSlider.controlSize = .small
        fill(freqSlider, after: 8)

        speedOut = valueLabel("")
        fill(pairRow(label("speed"), speedOut), after: 0)
        speedSlider = NSSlider(value: 1, minValue: 0.1, maxValue: 2, target: target { [unowned self] _ in
            demo.speed = speedSlider.doubleValue
            syncOutputs()
        }, action: #selector(ActionTarget.fire(_:)))
        speedSlider.controlSize = .small
        fill(speedSlider, after: 10)

        // toggles
        let toggles: [(String, (Bool) -> Void)] = [
            ("x-ray", { [unowned self] in renderer.xray = $0 }),
            ("muscles", { [unowned self] in renderer.showMuscles = $0 }),
            ("mesh", { [unowned self] in renderer.showWireframe = $0 }),
            ("follow", { [unowned self] in camera.follow = $0 }),
        ]
        let checkRow = NSStackView()
        checkRow.spacing = 10
        for (name, apply) in toggles {
            let b = NSButton(checkboxWithTitle: name, target: nil, action: nil)
            b.target = target { s in apply((s as! NSButton).state == .on) }
            b.action = #selector(ActionTarget.fire(_:))
            b.state = .on
            b.font = .systemFont(ofSize: 11)
            b.controlSize = .small
            checks[name] = b
            checkRow.addArrangedSubview(b)
        }
        fill(checkRow, after: 12)

        // separator + stats
        let sep = NSBox()
        sep.boxType = .separator
        fill(sep, after: 8)
        for name in ["distance", "sim time", "solver", "step cost"] {
            let v = valueLabel("")
            stats[name] = v
            fill(pairRow(label(name), v), after: 3)
        }
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(10, after: last) }
        let hint = NSTextField(wrappingLabelWithString: "drag the body to pull it · drag elsewhere to orbit · scroll to zoom · space pauses, R resets")
        hint.font = .systemFont(ofSize: 10)
        hint.textColor = dim.withAlphaComponent(0.8)
        fill(hint)

        view.addSubview(panel)
        layoutPanel()
    }

    func layoutPanel() {
        panel.subviews.first?.layoutSubtreeIfNeeded()
        let h = panel.subviews.first?.fittingSize.height ?? 400
        panel.frame = NSRect(x: 18, y: 18, width: 272, height: h)
    }

    private func syncOutputs() {
        freqOut.stringValue = String(format: "%.2f Hz", demo.frequency)
        speedOut.stringValue = String(format: "%.2fx", demo.speed)
    }

    func showStats() {
        stats["distance"]!.stringValue = String(format: "%.2f m", demo.distance)
        stats["sim time"]!.stringValue = String(format: "%.1f s", demo.walkTime)
        stats["solver"]!.stringValue = "\(demo.system.lastOptimIters) iters"
        stats["step cost"]!.stringValue = String(format: "%.2f ms", demo.stepCostMs)
    }

    func togglePlay() {
        demo.running.toggle()
        playButton.title = demo.running ? "pause" : "play"
    }

    func reset() {
        demo.reset()
        renderer.setCreature(demo.creature)
        camera.target = demo.system.centroid()
        showStats()
    }

    func key(_ k: String) -> Bool {
        switch k.lowercased() {
        case " ": togglePlay()
        case "r": reset()
        default: return false
        }
        return true
    }

    // MARK: grabbing

    /// Starts pulling the vertex under the cursor; false when there is none (then the drag orbits).
    func beginGrab(at p: CGPoint, viewSize: CGSize) -> Bool {
        guard let id = renderer.pickVertex(system: demo.system, x: p.x, y: p.y,
                                           width: viewSize.width, height: viewSize.height) else { return false }
        demo.system.grab = Grab(vertexId: id, target: demo.system.vertex(id))
        return true
    }

    /// Moves the grab target to where the view ray meets the plane through it facing the camera.
    func moveGrab(to p: CGPoint, viewSize: CGSize) {
        guard var grab = demo.system.grab else { return }
        let ndcX = Double(p.x / viewSize.width) * 2 - 1
        let ndcY = 1 - Double(p.y / viewSize.height) * 2
        let eye = camera.eye
        let forward = simd_normalize(camera.target - eye)
        let right = simd_normalize(simd_cross(forward, SIMD3(0, 1, 0)))
        let up = simd_cross(right, forward)
        let tanHalf = tan(camera.fov / 2)
        let aspect = Double(viewSize.width / max(1, viewSize.height))
        let dir = simd_normalize(forward + right * (ndcX * tanHalf * aspect) + up * (ndcY * tanHalf))
        let denom = simd_dot(dir, forward)
        guard abs(denom) >= 1e-4 else { return }
        let t = simd_dot(grab.target - eye, forward) / denom
        grab.target = eye + dir * t
        demo.system.grab = grab
    }

    // MARK: frame loop

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let wall = lastTime.map { now - $0 } ?? 0
        lastTime = now
        demo.advance(wall: wall)

        let c = demo.system.centroid()
        camera.lookAtSmooth(SIMD3(c.x, max(0.3, c.y), c.z), frames: max(wall * 60, 0))
        showStats()

        guard let rp = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let cb = renderer.queue.makeCommandBuffer(),
              let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        renderer.encode(enc, system: demo.system, camera: camera, aMin: demo.cpg.params.aMin, size: view.drawableSize)
        enc.endEncoding()
        cb.present(drawable)
        cb.commit()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    // MARK: offscreen check of the window (nothing is shown on screen)

    /// Drives every control through its real action, checks the result, then renders the
    /// view and the panel into one PNG.
    func uiShot(to path: String, walkSteps: Int) throws -> Bool {
        view.isPaused = true
        var ok = true
        func expect(_ c: Bool, _ what: String) {
            print("\(c ? "PASS" : "FAIL")  ui: \(what)")
            if !c { ok = false }
        }
        func fire(_ c: NSControl) { c.sendAction(c.action, to: c.target) }

        let sprint = gaits.firstIndex { $0.name == "sprint" }!
        gaitPopup.selectItem(at: sprint); fire(gaitPopup)
        expect(demo.cpg.params == gaits[sprint].params && abs(freqSlider.doubleValue - gaits[sprint].params.freq) < 1e-9
               && freqOut.stringValue == String(format: "%.2f Hz", gaits[sprint].params.freq),
               "gait popup selects sprint and moves the frequency slider (\(freqOut.stringValue))")
        freqSlider.doubleValue = 2.0; fire(freqSlider)
        expect(demo.frequency == 2.0 && freqOut.stringValue == "2.00 Hz", "frequency slider sets the CPG frequency")
        expect(gaits[sprint].params.freq == 2.2758, "editing the frequency leaves the preset alone")
        speedSlider.doubleValue = 0.5; fire(speedSlider)
        expect(demo.speed == 0.5 && speedOut.stringValue == "0.50x", "speed slider sets playback speed")
        for (name, get) in [("x-ray", { self.renderer.xray }), ("muscles", { self.renderer.showMuscles }),
                            ("mesh", { self.renderer.showWireframe }), ("follow", { self.camera.follow })] {
            let b = checks[name]!
            b.state = .off; fire(b)
            let off = !get()
            b.state = .on; fire(b)
            expect(off && get(), "\(name) checkbox toggles")
        }
        fire(playButton)
        expect(!demo.running && playButton.title == "play", "pause button pauses")
        expect(demo.advance(wall: 0.05) == 0, "a paused demo does not step")
        fire(playButton)
        expect(demo.running && playButton.title == "pause", "play button resumes")
        expect(key(" ") && !demo.running && key(" ") && demo.running, "space toggles pause")

        // a grab through the same path as the mouse
        for _ in 0..<40 { demo.step() }
        let size = CGSize(width: 1280, height: 800)
        let c0 = demo.system.centroid()
        camera.target = SIMD3(c0.x, max(0.3, c0.y), c0.z)
        _ = renderer.renderImage(system: demo.system, camera: camera, aMin: 0.35, width: 1280, height: 800)
        let cv = renderer.viewProj * SIMD4<Float>(Float(c0.x), Float(c0.y) + 0.2, Float(c0.z), 1)
        let screen = CGPoint(x: (Double(cv.x / cv.w) * 0.5 + 0.5) * 1280, y: (0.5 - Double(cv.y / cv.w) * 0.5) * 800)
        let grabbed = beginGrab(at: screen, viewSize: size)
        expect(grabbed, "clicking the body grabs a vertex")
        if grabbed, let id = demo.system.grab?.vertexId {
            let before = demo.system.vertex(id)
            moveGrab(to: CGPoint(x: screen.x, y: screen.y - 120), viewSize: size)
            for _ in 0..<10 { demo.step() }
            let after = demo.system.vertex(id)
            expect(after.y > before.y + 0.15, String(format: "dragging up lifts the grabbed vertex (%.2f -> %.2f m)", before.y, after.y))
        }
        demo.system.grab = nil
        expect(!beginGrab(at: CGPoint(x: 1200, y: 60), viewSize: size), "clicking empty space does not grab (it orbits)")

        fire(resetButton)
        expect(demo.simTime == 0 && demo.start == nil && demo.frequency == 2.0, "reset rebuilds the creature and keeps the gait settings")

        // the picture: the evolved gait after `walkSteps` steps
        gaitPopup.selectItem(at: 0); fire(gaitPopup)
        speedSlider.doubleValue = 1; fire(speedSlider)
        fire(resetButton)
        for _ in 0..<walkSteps { demo.step() }
        let c = demo.system.centroid()
        camera.target = SIMD3(c.x, max(0.3, c.y), c.z)
        showStats()
        expect(demo.distance > 1, String(format: "the creature walks (%.2f m in %.1f s)", demo.distance, demo.walkTime))

        window.setContentSize(size)
        layoutPanel()
        let scale = 2
        let W = Int(size.width) * scale, H = Int(size.height) * scale
        guard let scene = renderer.renderImage(system: demo.system, camera: camera, aMin: demo.cpg.params.aMin, width: W, height: H),
              let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(scene, in: CGRect(x: 0, y: 0, width: W, height: H))
        if let rep = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) {
            panel.cacheDisplay(in: panel.bounds, to: rep)
            if let img = rep.cgImage {
                let f = panel.frame
                ctx.draw(img, in: CGRect(x: f.minX * CGFloat(scale), y: CGFloat(H) - f.maxY * CGFloat(scale),
                                         width: f.width * CGFloat(scale), height: f.height * CGFloat(scale)))
            }
        }
        guard let out = ctx.makeImage() else { return false }
        try writePNG(out, to: path)
        print("wrote \(path) (\(W)x\(H))")
        return ok
    }
}

func runApp(device: MTLDevice, gaitIndex: Int, uiShot: String?) throws {
    let renderer = try Renderer(device: device)
    let app = NSApplication.shared
    app.setActivationPolicy(uiShot == nil ? .regular : .prohibited)
    let controller = AppController(renderer: renderer, gaitIndex: gaitIndex)

    if let path = uiShot {
        exit(try controller.uiShot(to: path, walkSteps: 150) ? 0 : 1)
    }

    let menu = NSMenu()
    let appItem = NSMenuItem()
    menu.addItem(appItem)
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "Quit algovivo3d", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    app.mainMenu = menu
    app.delegate = controller
    withExtendedLifetime(controller) { app.run() }
}
