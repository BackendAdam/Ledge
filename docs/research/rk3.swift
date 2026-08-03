import AppKit
import RealityKit
import Foundation
import CoreMedia
import Combine

var bag: [AnyCancellable] = []
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// E1: can we run FASTER than real time with a manual timebase?
func e1(simSeconds: Double) {
    var t: CMTimebase?
    CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &t)
    CMTimebaseSetTime(t!, time: .zero); CMTimebaseSetRate(t!, rate: 0)

    let v = ARView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
    let anchor = AnchorEntity(world: .zero)
    let root = Entity()
    var sim = PhysicsSimulationComponent()
    sim.gravity = [0, -9.81, 0]
    sim.clock = t!
    root.components.set(sim)
    anchor.addChild(root)

    let box = ModelEntity(mesh: .generateBox(size: 0.2))
    let s = ShapeResource.generateBox(size: [0.2, 0.2, 0.2])
    box.components.set(CollisionComponent(shapes: [s]))
    var pb = PhysicsBodyComponent(shapes: [s], mass: 1, material: nil, mode: .dynamic)
    pb.isAffectedByGravity = true
    box.components.set(pb); box.components.set(PhysicsMotionComponent())
    box.position = [0, 0, 0]
    root.addChild(box)
    v.scene.addAnchor(anchor)

    var sims = 0
    var simDts: [Double] = []
    v.scene.subscribe(to: PhysicsSimulationEvents.DidSimulate.self) { e in sims += 1; simDts.append(e.deltaTime) }.store(in: &bag)

    let wall0 = Date()
    var now = CMTime.zero
    let step = CMTime(value: 1, timescale: 240)
    let n = Int(simSeconds * 240)
    for _ in 0..<n {
        now = CMTimeAdd(now, step)
        CMTimebaseSetTime(t!, time: now)
        RunLoop.current.run(mode: .default, before: Date())   // pump without waiting
    }
    let wall = Date().timeIntervalSince(wall0)
    let y = Double(box.position(relativeTo: nil).y)
    let analytic = -0.5 * 9.81 * simSeconds * simSeconds
    print(String(format: "E1 simSeconds=%.2f wall=%.3fs steps=%d y=%.5f analytic=%.5f err=%.5f",
                 simSeconds, wall, sims, y, analytic, y - analytic))
    let uniq = Set(simDts.map { Int(($0*1e6).rounded()) })
    print("   physics deltaTime unique values (us): \(Array(uniq).sorted().prefix(8))  count=\(uniq.count)")
}

e1(simSeconds: 1.0)
e1(simSeconds: 10.0)
