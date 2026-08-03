import AppKit
import RealityKit
import Foundation
import Combine

var bag: [any Cancellable] = []
let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// Tipping test: static floor, constant horizontal inertial accel `a` (g units) applied as -m*a at COM.
// Analytic tipping threshold for a rigid block w x h: a_crit = g * (w/2)/(h/2) = g*w/h  (rocking about an edge)
func tip(w: Float, h: Float, aG: Float, mu: Float, mass: Float, seconds: Double, pos: Int, vel: Int) -> (Float, Float) {
    let v = ARView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
    let anchor = AnchorEntity(world: .zero); let root = Entity()
    var sim = PhysicsSimulationComponent()
    sim.solverIterations = .init(positionIterations: pos, velocityIterations: vel)
    root.components.set(sim); anchor.addChild(root)
    let mat = PhysicsMaterialResource.generate(staticFriction: mu, dynamicFriction: mu, restitution: 0)

    let fs = ShapeResource.generateBox(size: [10, 0.2, 10])
    let floor = ModelEntity(mesh: .generateBox(size: [10, 0.2, 10]))
    floor.components.set(CollisionComponent(shapes: [fs]))
    floor.components.set(PhysicsBodyComponent(massProperties: .default, material: mat, mode: .static))
    floor.position = [0, -0.1, 0]; root.addChild(floor)

    let sz = SIMD3<Float>(w, h, 0.5)
    let bs = ShapeResource.generateBox(size: sz)
    let box = ModelEntity(mesh: .generateBox(size: sz))
    box.components.set(CollisionComponent(shapes: [bs]))
    var pb = PhysicsBodyComponent(shapes: [bs], mass: mass, material: mat, mode: .dynamic)
    pb.isAffectedByGravity = true; pb.linearDamping = 0; pb.angularDamping = 0
    box.components.set(pb); box.components.set(PhysicsMotionComponent())
    box.position = [0, h/2 + 0.0005, 0]; root.addChild(box)
    v.scene.addAnchor(anchor)

    var maxTilt: Float = 0
    bag.append(v.scene.subscribe(to: PhysicsSimulationEvents.WillSimulate.self) { _ in
        box.addForce([mass * aG * 9.81, 0, 0], relativeTo: nil)
        let up = box.orientation(relativeTo: nil).act(SIMD3<Float>(0,1,0))
        maxTilt = max(maxTilt, acos(min(1, up.y)) * 180 / .pi)
    })
    let dl = Date().addingTimeInterval(seconds)
    while Date() < dl { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002)) }
    let up = box.orientation(relativeTo: nil).act(SIMD3<Float>(0,1,0))
    return (acos(min(1, up.y)) * 180 / .pi, maxTilt)
}

print("analytic tip threshold for 0.3x1.8 block = \(0.3/1.8) g = 0.167 g")
for a in [Float(0.10), 0.14, 0.20, 0.30, 0.50] {
    let r = tip(w: 0.3, h: 1.8, aG: a, mu: 1.0, mass: 60, seconds: 2.0, pos: 16, vel: 8)
    print(String(format: "a=%.2fg mu=1.0 -> finalTilt=%.2f deg maxTilt=%.2f", a, r.0, r.1))
}
// solver iteration sensitivity
for it in [(4,2),(16,8),(64,32)] {
    let r = tip(w: 0.3, h: 1.8, aG: 0.20, mu: 1.0, mass: 60, seconds: 2.0, pos: it.0, vel: it.1)
    print("iters=\(it) a=0.20g -> finalTilt=\(r.0)")
}
// mass-ratio jitter: heavy body resting on light body
func massRatio() {
    let v = ARView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
    let anchor = AnchorEntity(world: .zero); let root = Entity()
    root.components.set(PhysicsSimulationComponent()); anchor.addChild(root)
    let mat = PhysicsMaterialResource.generate(staticFriction: 0.6, dynamicFriction: 0.5, restitution: 0)
    let fs = ShapeResource.generateBox(size: [4, 0.2, 4])
    let floor = ModelEntity(mesh: .generateBox(size: [4,0.2,4]))
    floor.components.set(CollisionComponent(shapes: [fs]))
    floor.components.set(PhysicsBodyComponent(massProperties: .default, material: mat, mode: .static))
    floor.position = [0,-0.1,0]; root.addChild(floor)

    let ls = ShapeResource.generateBox(size: [0.3,0.1,0.3])
    let light = ModelEntity(mesh: .generateBox(size: [0.3,0.1,0.3]))
    light.components.set(CollisionComponent(shapes: [ls]))
    light.components.set(PhysicsBodyComponent(shapes: [ls], mass: 0.2, material: mat, mode: .dynamic))
    light.components.set(PhysicsMotionComponent()); light.position = [0,0.05,0]; root.addChild(light)

    let hs = ShapeResource.generateBox(size: [0.6,1.0,0.6])
    let heavy = ModelEntity(mesh: .generateBox(size: [0.6,1.0,0.6]))
    heavy.components.set(CollisionComponent(shapes: [hs]))
    heavy.components.set(PhysicsBodyComponent(shapes: [hs], mass: 500, material: mat, mode: .dynamic))
    heavy.components.set(PhysicsMotionComponent()); heavy.position = [0,0.601,0]; root.addChild(heavy)
    v.scene.addAnchor(anchor)

    var ys: [Float] = []
    bag.append(v.scene.subscribe(to: PhysicsSimulationEvents.DidSimulate.self) { _ in
        ys.append(heavy.position(relativeTo: nil).y)
    })
    let dl = Date().addingTimeInterval(4.0)
    while Date() < dl { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002)) }
    let tail = Array(ys.suffix(120))
    let mn = tail.min() ?? 0, mx = tail.max() ?? 0
    print(String(format: "massRatio 2500:1  heavy y start=0.601 final=%.5f  last2s min=%.5f max=%.5f jitter=%.6f m  lightY=%.5f",
                 ys.last ?? 0, mn, mx, mx-mn, light.position(relativeTo: nil).y))
}
massRatio()
