import AppKit
import RealityKit
import Foundation
import Combine
var bag: [any Cancellable] = []
let app = NSApplication.shared; app.setActivationPolicy(.accessory)

func rest(mass: Float, size: SIMD3<Float>, seconds: Double, gravityScale: Float = 1) -> Float {
    let v = ARView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
    let anchor = AnchorEntity(world: .zero); let root = Entity()
    var sim = PhysicsSimulationComponent(); sim.gravity = [0, -9.81 * gravityScale, 0]
    root.components.set(sim); anchor.addChild(root)
    let mat = PhysicsMaterialResource.generate(staticFriction: 0.6, dynamicFriction: 0.5, restitution: 0)
    let fs = ShapeResource.generateBox(size: [10, 0.4, 10])
    let floor = ModelEntity(mesh: .generateBox(size: [10, 0.4, 10]))
    floor.components.set(CollisionComponent(shapes: [fs]))
    floor.components.set(PhysicsBodyComponent(massProperties: .default, material: mat, mode: .static))
    floor.position = [0, -0.2, 0]; root.addChild(floor)
    let bs = ShapeResource.generateBox(size: size)
    let b = ModelEntity(mesh: .generateBox(size: size))
    b.components.set(CollisionComponent(shapes: [bs]))
    b.components.set(PhysicsBodyComponent(shapes: [bs], mass: mass, material: mat, mode: .dynamic))
    b.components.set(PhysicsMotionComponent())
    b.position = [0, size.y/2 + 0.0002, 0]; root.addChild(b)
    v.scene.addAnchor(anchor)
    let dl = Date().addingTimeInterval(seconds)
    while Date() < dl { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002)) }
    return size.y/2 - b.position(relativeTo: nil).y  // penetration depth
}
for m in [Float(0.2), 1, 10, 100, 500, 2000] {
    print(String(format: "mass=%.1f kg  penetration into static floor = %.6f m", m, rest(mass: m, size: [0.5,0.5,0.5], seconds: 2.5)))
}
// smallest practical object
for s in [Float(0.5), 0.1, 0.02, 0.005, 0.001] {
    print(String(format: "cube edge=%.4f m  penetration=%.6f m (%.1f%% of edge)", s, rest(mass: 1, size: [s,s,s], seconds: 2.0),
                 100 * rest(mass: 1, size: [s,s,s], seconds: 2.0) / s))
}
