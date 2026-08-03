import AppKit
import RealityKit
import Foundation
import CoreMedia
import Combine

var bag: [AnyCancellable] = []

func build(_ view: ARView, useSimComponent: Bool, timebase: CMTimebase?) -> (ModelEntity, Entity) {
    let anchor = AnchorEntity(world: .zero)
    let root = Entity()
    anchor.addChild(root)

    if useSimComponent {
        var sim = PhysicsSimulationComponent()
        sim.gravity = [0, -9.81, 0]
        sim.solverIterations = .init(positionIterations: 16, velocityIterations: 8)
        if let tb { sim.clock = tb }
        root.components.set(sim)
    }

    let floorShape = ShapeResource.generateBox(size: [4, 0.1, 4])
    let floor = ModelEntity(mesh: .generateBox(size: [4, 0.1, 4]))
    floor.components.set(CollisionComponent(shapes: [floorShape]))
    floor.components.set(PhysicsBodyComponent(massProperties: .default, material: nil, mode: .static))
    floor.position = [0, -0.05, 0]
    root.addChild(floor)

    let s = ShapeResource.generateBox(size: [0.2, 0.2, 0.2])
    let box = ModelEntity(mesh: .generateBox(size: 0.2))
    box.components.set(CollisionComponent(shapes: [s]))
    var pb = PhysicsBodyComponent(shapes: [s], mass: 1.0, material: .generate(staticFriction: 0.6, dynamicFriction: 0.5, restitution: 0.0), mode: .dynamic)
    pb.isAffectedByGravity = true
    box.components.set(pb)
    box.components.set(PhysicsMotionComponent())
    box.position = [0, 2.0, 0]
    root.addChild(box)

    view.scene.addAnchor(anchor)
    return (box, root)
}
var tb: CMTimebase? = nil

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

func run(_ label: String, useSim: Bool, seconds: Double, clockDriven: Bool) -> Float {
    var timebase: CMTimebase? = nil
    if clockDriven {
        var t: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &t)
        CMTimebaseSetTime(t!, time: .zero)
        CMTimebaseSetRate(t!, rate: 0.0)
        timebase = t
    }
    tb = timebase
    let v = ARView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
    let (box, _) = build(v, useSimComponent: useSim, timebase: timebase)
    var updates = 0
    var dts: [Double] = []
    v.scene.subscribe(to: SceneEvents.Update.self) { e in updates += 1; dts.append(e.deltaTime) }.store(in: &bag)
    var sims = 0
    v.scene.subscribe(to: PhysicsSimulationEvents.DidSimulate.self) { e in sims += 1 }.store(in: &bag)

    if clockDriven, let t = timebase {
        // step the timebase manually in 1/120 increments, pumping the runloop
        var now = CMTime.zero
        let step = CMTime(value: 1, timescale: 120)
        let n = Int(seconds * 120)
        for _ in 0..<n {
            now = CMTimeAdd(now, step)
            CMTimebaseSetTime(t, time: now)
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.001))
        }
    } else {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002)) }
    }
    let y = box.position(relativeTo: nil).y
    let uniq = Set(dts.map { Int($0 * 1_000_000) })
    print("\(label): y=\(y) sceneUpdates=\(updates) didSimulate=\(sims) dtSamples=\(dts.prefix(6).map{String(format:"%.5f",$0)}) uniqueDts=\(uniq.count)")
    return y
}

let a = run("A wall-clock 2.0s no sim comp", useSim: false, seconds: 2.0, clockDriven: false)
let b = run("B wall-clock 2.0s no sim comp (repeat)", useSim: false, seconds: 2.0, clockDriven: false)
let c = run("C simComp + manual timebase 2.0s", useSim: true, seconds: 2.0, clockDriven: true)
let d = run("D simComp + manual timebase 2.0s (repeat)", useSim: true, seconds: 2.0, clockDriven: true)
print("determinism wallclock: \(a) vs \(b) diff=\(abs(a-b))")
print("determinism timebase: \(c) vs \(d) diff=\(abs(c-d))")
