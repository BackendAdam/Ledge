import AppKit
import RealityKit
import Foundation
import Combine
var bag: [any Cancellable] = []
let app = NSApplication.shared; app.setActivationPolicy(.accessory)

func bench(n: Int, seconds: Double) {
    let v = ARView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
    let anchor = AnchorEntity(world: .zero); let root = Entity()
    root.components.set(PhysicsSimulationComponent()); anchor.addChild(root)
    let mat = PhysicsMaterialResource.generate(staticFriction: 0.6, dynamicFriction: 0.5, restitution: 0)
    let fs = ShapeResource.generateBox(size: [40, 0.4, 40])
    let floor = ModelEntity(mesh: .generateBox(size: [40, 0.4, 40]))
    floor.components.set(CollisionComponent(shapes: [fs]))
    floor.components.set(PhysicsBodyComponent(massProperties: .default, material: mat, mode: .static))
    floor.position = [0, -0.2, 0]; root.addChild(floor)
    let bs = ShapeResource.generateBox(size: [0.2, 0.2, 0.2])
    let mesh = MeshResource.generateBox(size: 0.2)
    let side = Int(ceil(Double(n).squareRoot()))
    for i in 0..<n {
        let e = ModelEntity(mesh: mesh)
        e.components.set(CollisionComponent(shapes: [bs]))
        e.components.set(PhysicsBodyComponent(shapes: [bs], mass: 1, material: mat, mode: .dynamic))
        e.components.set(PhysicsMotionComponent())
        e.position = [Float(i % side) * 0.25 - Float(side) * 0.125, 0.1 + Float(i / side) * 0.0, Float(i / side) * 0.25]
        root.addChild(e)
    }
    v.scene.addAnchor(anchor)
    var steps = 0
    bag.append(v.scene.subscribe(to: PhysicsSimulationEvents.DidSimulate.self) { _ in steps += 1 })
    let t0 = Date(); let dl = t0.addingTimeInterval(seconds)
    while Date() < dl { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.001)) }
    let wall = Date().timeIntervalSince(t0)
    print(String(format: "n=%5d  physicsSteps=%4d in %.2fs -> %.1f Hz (60 = realtime)", n, steps, wall, Double(steps)/wall))
}
for n in [100, 500, 1000, 2000, 5000] { bench(n: n, seconds: 3.0) }
