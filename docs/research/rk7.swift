import AppKit
import RealityKit
import Foundation
import Combine
var bag: [any Cancellable] = []
let app = NSApplication.shared; app.setActivationPolicy(.accessory)

func stack(heavyMass: Float, lightMass: Float, iters: (Int, Int), seconds: Double) -> (Float, Float, Float) {
    let v = ARView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
    let anchor = AnchorEntity(world: .zero); let root = Entity()
    var sim = PhysicsSimulationComponent()
    sim.solverIterations = .init(positionIterations: iters.0, velocityIterations: iters.1)
    root.components.set(sim); anchor.addChild(root)
    let mat = PhysicsMaterialResource.generate(staticFriction: 0.6, dynamicFriction: 0.5, restitution: 0)
    let fs = ShapeResource.generateBox(size: [10, 0.4, 10])
    let floor = ModelEntity(mesh: .generateBox(size: [10, 0.4, 10]))
    floor.components.set(CollisionComponent(shapes: [fs]))
    floor.components.set(PhysicsBodyComponent(massProperties: .default, material: mat, mode: .static))
    floor.position = [0, -0.2, 0]; root.addChild(floor)

    let ls = ShapeResource.generateBox(size: [0.4, 0.1, 0.4])
    let light = ModelEntity(mesh: .generateBox(size: [0.4, 0.1, 0.4]))
    light.components.set(CollisionComponent(shapes: [ls]))
    light.components.set(PhysicsBodyComponent(shapes: [ls], mass: lightMass, material: mat, mode: .dynamic))
    light.components.set(PhysicsMotionComponent()); light.position = [0, 0.05, 0]; root.addChild(light)

    let hs = ShapeResource.generateBox(size: [0.6, 1.0, 0.6])
    let heavy = ModelEntity(mesh: .generateBox(size: [0.6, 1.0, 0.6]))
    heavy.components.set(CollisionComponent(shapes: [hs]))
    heavy.components.set(PhysicsBodyComponent(shapes: [hs], mass: heavyMass, material: mat, mode: .dynamic))
    heavy.components.set(PhysicsMotionComponent()); heavy.position = [0, 0.6002, 0]; root.addChild(heavy)
    v.scene.addAnchor(anchor)

    var ys: [Float] = []
    bag.append(v.scene.subscribe(to: PhysicsSimulationEvents.DidSimulate.self) { _ in ys.append(heavy.position(relativeTo: nil).y) })
    let dl = Date().addingTimeInterval(seconds)
    while Date() < dl { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002)) }
    let tail = Array(ys.suffix(90))
    return (ys.last ?? 0, (tail.max() ?? 0) - (tail.min() ?? 0), light.position(relativeTo: nil).y)
}
print("ideal: heavy y = 0.600, light y = 0.050")
for r in [Float(1), 5, 25, 100, 500, 2500] {
    let s = stack(heavyMass: 0.2 * r, lightMass: 0.2, iters: (16, 8), seconds: 3.0)
    print(String(format: "massRatio=%6.0f:1  heavyY=%.5f (sink %.4f m)  jitter=%.6f  lightY=%.5f", r, s.0, 0.6 - s.0, s.1, s.2))
}
for it in [(4,2),(16,8),(64,32),(255,255)] {
    let s = stack(heavyMass: 500, lightMass: 0.2, iters: it, seconds: 3.0)
    print(String(format: "iters=%@  heavyY=%.5f sink=%.4f jitter=%.6f", "\(it)", s.0, 0.6 - s.0, s.1))
}
