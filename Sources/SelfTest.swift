import Foundation

// --self-test: the Swift physics against the JavaScript original (Tests/reference.json,
// written by tools/make-reference.sh), plus the original's own checks.

private struct Checker {
    var failures = 0
    mutating func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        print("\(ok ? "PASS" : "FAIL")  \(name)\(detail.isEmpty ? "" : "  " + detail)")
        if !ok { failures += 1 }
    }
}

func referenceURL() -> URL? {
    let candidates = [
        Bundle.main.resourceURL?.appendingPathComponent("reference.json"),
        URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Tests/reference.json"),
    ]
    return candidates.compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
}

private func floats(_ any: Any?) -> [Float] { (any as? [NSNumber] ?? []).map { $0.floatValue } }
private func ints(_ any: Any?) -> [Int] { (any as? [NSNumber] ?? []).map { $0.intValue } }

func runSelfTest() -> Bool {
    var c = Checker()

    // ------------------------------------------------------------ mesh vs JS
    guard let url = referenceURL(), let data = try? Data(contentsOf: url),
          let ref = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        print("FAIL  could not read Tests/reference.json (run tools/make-reference.sh)")
        return false
    }
    print("reference: \(url.path)")

    var creature = quadruped()
    creature.placeOnGround()
    let mesh = ref["mesh"] as! [String: Any]
    c.check("vertex positions match JS bit for bit", creature.pos == floats(mesh["pos"]),
            "\(creature.numVertices) vertices")
    let refTets = (mesh["tets"] as! [[NSNumber]]).map { $0.map(\.int32Value) }
    c.check("tetrahedra match JS", refTets == creature.tets.map { [$0.0, $0.1, $0.2, $0.3] },
            "\(creature.tets.count) tetrahedra")
    let refMuscles = (mesh["muscles"] as! [[NSNumber]]).map { $0.map(\.int32Value) }
    c.check("muscles match JS", refMuscles == creature.muscles.map { [$0.0, $0.1] },
            "\(creature.muscles.count) muscles")
    let refGroups = (mesh["groups"] as! [[String: Any]]).map { ($0["name"] as! String, ints($0["muscleIds"])) }
    c.check("muscle groups match JS",
            refGroups.map(\.0) == creature.groups.map(\.name) && refGroups.map(\.1) == creature.groups.map(\.muscleIds),
            "\(creature.groups.count) groups")
    c.check("surface faces match JS", ints(mesh["faces"]) == creature.faces.map(Int.init),
            "\(creature.faces.count / 3) triangles")
    let b = blob(size: 2)
    let blobRef = ref["blob"] as! [String: Any]
    c.check("blob mesh matches JS", b.pos == floats(blobRef["pos"]) && ints(blobRef["faces"]) == b.faces.map(Int.init))

    // ------------------------------------------------------------ rest state
    do {
        let s = System<Double>()
        s.set(pos: b.pos, tets: b.tets, muscles: b.muscles)
        let e = s.pos.withUnsafeBufferPointer { s.tetsEnergy($0.baseAddress!, nil, 0) }
        c.check("elastic energy vanishes in the rest configuration", abs(e) < 1e-6, "E = \(e)")
    }

    // ------------------------------------------------------------ gradient check (Double storage)
    do {
        let s = System<Double>()
        s.set(pos: b.pos, tets: b.tets, muscles: b.muscles)
        let n = s.numVertices * 3
        var seed: UInt64 = 7
        func rand() -> Double {
            seed = (seed &* 1103515245 &+ 12345) % 2147483648
            return Double(seed) / 2147483648 - 0.5
        }
        var x = s.pos
        for i in 0..<n {
            x[i] += rand() * 0.15
            s.pos[i] += rand() * 0.05
            s.y[i] = x[i] + rand() * 0.05
        }
        for i in 0..<(n / 3) { x[i * 3 + 1] -= 0.2 }       // push into the ground
        for i in 0..<s.numMuscles { s.a[i] = 0.5 + 0.4 * rand() }
        s.grab = Grab(vertexId: 3, target: SIMD3(0.1, 0.5, -0.2))

        var grad = [Double](repeating: 0, count: n)
        _ = s.loss(x, grad: &grad)
        let eps = 1e-6
        var maxRel = 0.0
        for i in 0..<n {
            let p = x[i]
            x[i] = p + eps; let e1 = s.loss(x)
            x[i] = p - eps; let e0 = s.loss(x)
            x[i] = p
            let fd = (e1 - e0) / (2 * eps)
            maxRel = max(maxRel, abs(fd - grad[i]) / max(1, abs(fd)))
        }
        c.check("analytic gradient matches finite differences (all terms + grab)", maxRel < 1e-4,
                String(format: "max relative error = %.2e", maxRel))
    }

    // ------------------------------------------------------------ trajectories vs JS
    let runs = ref["runs"] as! [String: Any]
    for gaitName in ["evolved", "sprint", "trot"] {
        let run = runs[gaitName] as! [String: Any]
        let snaps = run["snaps"] as! [String: [String: Any]]
        let refIters = ints(run["iters"])
        let refCentroids = (run["centroids"] as! [[NSNumber]]).map { SIMD3($0[0].doubleValue, $0[1].doubleValue, $0[2].doubleValue) }

        var cr = quadruped(); cr.placeOnGround()
        let sys = System<Float>()
        sys.set(pos: cr.pos, tets: cr.tets, muscles: cr.muscles)
        let cpg = Cpg(creature: cr, params: gaits.first { $0.name == gaitName }!.params)
        var iters: [Int] = [], firstDiverged: Int? = nil
        var exactUpTo = 0
        var report: [String] = []
        for step in 1...230 {
            if step <= 30 { for i in 0..<sys.numMuscles { sys.a[i] = 1 } } else { cpg.step(sys) }
            sys.step()
            iters.append(sys.lastOptimIters)
            if let snap = snaps[String(step)] {
                let rp = floats(snap["pos"]), rv = floats(snap["vel"]), ra = floats(snap["a"])
                var dp: Float = 0
                for i in 0..<rp.count { dp = max(dp, abs(rp[i] - sys.pos[i])) }
                let exact = rp == sys.pos && rv == sys.vel && ra == sys.a
                if exact && firstDiverged == nil { exactUpTo = step }
                if !exact && firstDiverged == nil { firstDiverged = step }
                report.append("\(step):\(exact ? "=" : String(format: "%.1e", dp))")
            }
        }
        c.check("\(gaitName): bit-identical to JS (positions, velocities, muscles) through step 230", exactUpTo == 230,
                "max |dx| at " + report.joined(separator: " "))
        c.check("\(gaitName): optimizer iteration counts match JS on every step", iters == refIters)
        let fwd = sys.centroid().x - refCentroids[29].x
        let refFwd = refCentroids[229].x - refCentroids[29].x
        c.check("\(gaitName): distance walked in 200 steps equals JS", fwd == refFwd,
                String(format: "swift %.4f m, js %.4f m", fwd, refFwd))
    }

    // ------------------------------------------------------------ falling body
    do {
        var cr = quadruped(); cr.placeOnGround(clearance: 0.4)
        let s = System<Float>()
        s.set(pos: cr.pos, tets: cr.tets, muscles: cr.muscles)
        for _ in 0..<Int((3 / s.h).rounded()) { s.step() }
        var finite = true, minY = Double.infinity, maxSpeed = 0.0
        for i in 0..<s.numVertices {
            for j in 0..<3 {
                let p = Double(s.pos[i * 3 + j]), v = Double(s.vel[i * 3 + j])
                if !p.isFinite || !v.isFinite { finite = false }
                maxSpeed = max(maxSpeed, abs(v))
            }
            minY = min(minY, Double(s.pos[i * 3 + 1]))
        }
        let cen = s.centroid()
        c.check("a dropped body stays finite", finite)
        c.check("a dropped body comes to rest", maxSpeed < 0.1, String(format: "max |v| = %.4f", maxSpeed))
        c.check("a dropped body does not sink through the ground", minY > -0.05, String(format: "min y = %.4f", minY))
        c.check("a dropped body does not collapse", cen.y > 0.15, String(format: "centroid y = %.3f", cen.y))
    }

    print(c.failures == 0 ? "\nall checks passed" : "\n\(c.failures) check(s) failed")
    return c.failures == 0
}
