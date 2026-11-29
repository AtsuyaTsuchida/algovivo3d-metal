import Foundation

/// The running demo: one creature, its physics and its controller, stepped on a fixed clock.
/// Shared by the window and the headless tools so both run exactly the same loop as
/// demo/main.js in the original.
final class Demo {
    /// The creature settles under gravity for a moment before the controller starts,
    /// which is also what the original's offline gait search does.
    static let settleTime = 1.0
    /// at most this many physics steps per displayed frame, as in the original
    static let maxStepsPerFrame = 6

    private(set) var creature: Creature
    private(set) var system: System<Float>
    private(set) var cpg: Cpg
    private(set) var gaitIndex: Int
    private(set) var simTime = 0.0
    private(set) var start: SIMD3<Double>?
    private var accumulator = 0.0
    private(set) var stepCostMs = 0.0
    var speed = 1.0
    var running = true

    init(gaitIndex: Int = 0) {
        self.gaitIndex = gaitIndex
        var c = quadruped()
        c.placeOnGround()
        creature = c
        system = System<Float>()
        system.set(pos: c.pos, tets: c.tets, muscles: c.muscles)
        cpg = Cpg(creature: c, params: gaits[gaitIndex].params)
    }

    /// Rebuilds the creature, keeping the selected gait and frequency.
    func reset() {
        let params = cpg.params
        var c = quadruped()
        c.placeOnGround()
        creature = c
        system = System<Float>()
        system.set(pos: c.pos, tets: c.tets, muscles: c.muscles)
        cpg = Cpg(creature: c, params: params)
        simTime = 0
        start = nil
        accumulator = 0
    }

    /// A copy of the preset, so that editing the frequency does not rewrite it.
    func selectGait(_ index: Int) {
        gaitIndex = index
        cpg.params = gaits[index].params
    }

    var frequency: Double {
        get { cpg.params.freq }
        set { cpg.params.freq = newValue }
    }

    /// One physics step, exactly as in the original's frame loop.
    func step() {
        if simTime >= Demo.settleTime { cpg.step(system, dt: system.h) }
        else { for i in 0..<system.numMuscles { system.a[i] = 1 } }
        system.step()
        simTime += system.h
        if start == nil && simTime >= Demo.settleTime { start = system.centroid() }
    }

    /// Advances by `wall` seconds of real time (scaled by `speed`); returns steps taken.
    @discardableResult
    func advance(wall: Double) -> Int {
        guard running else { return 0 }
        accumulator += min(wall, 0.1) * speed
        let h = system.h
        var steps = 0
        let t0 = DispatchTime.now().uptimeNanoseconds
        while accumulator >= h && steps < Demo.maxStepsPerFrame {
            step()
            accumulator -= h
            steps += 1
        }
        if steps > 0 {
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6 / Double(steps)
            stepCostMs += (ms - stepCostMs) * 0.1
        }
        return steps
    }

    /// Horizontal distance from where the controller took over.
    var distance: Double {
        guard let start else { return 0 }
        let c = system.centroid()
        return ((c.x - start.x) * (c.x - start.x) + (c.z - start.z) * (c.z - start.z)).squareRoot()
    }

    var walkTime: Double { max(0, simTime - Demo.settleTime) }
}
