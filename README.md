# algovivo3d-metal

A native macOS (Swift + Metal) port of [algovivo3d](https://github.com/AtsuyaTsuchida/algovivo3d): a quadruped made of
240 neo-Hookean tetrahedra and 48 muscles, stepped by backward Euler written as an energy
minimization, walking with a central pattern generator.

![the window](shots/ui.png)

```sh
./build.sh                       # -> build/Algovivo3D.app  (swiftc + metal, no dependencies)
open build/Algovivo3D.app
```

Same controls as the web demo: pause / reset, gait (evolved, sprint, trot, pace, bound,
walk), frequency, playback speed, x-ray / muscles / mesh / follow. Drag the body to pull a
vertex, drag elsewhere to orbit, scroll or pinch to zoom, space pauses, R resets.

## what is where

```
Sources/System.swift    the physics: loss, gradients, backward Euler by gradient descent
Sources/Mesh.swift      cells -> 5 tetrahedra each, surface extraction
Sources/Creature.swift  the quadruped and its lift / swing / push muscle groups
Sources/Cpg.swift       the pattern generator and the gait presets
Sources/Demo.swift      fixed-step loop (1 s settle, at most 6 steps per frame)
Sources/Renderer.swift  Metal renderer, orbit camera, picking, offscreen PNGs
Shaders/Render.metal    ground grid, shadow, muscle ribbons, two-pass translucent body, wireframe
Sources/App.swift       window, panel, mouse, --ui-shot
Sources/SelfTest.swift  --self-test
tools/make-reference.sh dumps a run of the JavaScript original to Tests/reference.json
```

## faithfulness

The JavaScript original stores everything in `Float32Array` but computes in double
precision. `System<Float>` does the same: Float storage, Double arithmetic, the original's
evaluation order. The result is **bit-identical** to the JavaScript run: positions,
velocities and muscle commands agree exactly at every checked step up to 230 (settle +
200 walking steps) for the evolved, sprint and trot gaits, with the same optimizer
iteration count on every step.

The physics runs on the CPU (about 1.7 ms per step, 30 steps per second are needed for
real time); Metal draws. The body is small (132 vertices) and the solver is 100
sequential gradient-descent iterations with a line search, which is latency-bound rather
than throughput-bound.

Differences from the web demo: the shadow uses the stencil buffer so overlapping
triangles do not darken twice, the camera follow is frame-rate independent, and there
are keyboard shortcuts.

## checks (no window is opened)

```sh
B=build/Algovivo3D.app/Contents/MacOS/Algovivo3D
$B --self-test                                  # mesh, gradients, trajectories vs JS, drop test
$B --ui-shot shots/ui.png                       # drives every panel control, grabs, renders window
$B --shot 30:shots/settle.png,180:shots/walk.png --gait evolved
$B --bench --gait sprint
$B --video video/algovivo3d-4k.mp4                # every gait in turn, 3840x2160 60 fps H.264 (--fps --seconds --gaits)
tools/make-reference.sh                         # regenerate the JS reference (needs algovivo3d cloned next to this folder)
```

## credits

The formulation and parameters are from [algovivo](https://github.com/juniorrojas/algovivo)
by Junior Rojas (MIT); the 3D version is
[algovivo3d](https://github.com/AtsuyaTsuchida/algovivo3d).

MIT licensed, see [LICENSE](LICENSE).
