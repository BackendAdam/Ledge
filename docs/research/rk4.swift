import AppKit
import RealityKit
import Foundation
import CoreMedia
import Combine

var bag: [any Cancellable] = []
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let dt = 1.0 / 60.0

// Ground motion: 2 Hz sine, amplitude 0.5 g
let f = 2.0, ampA = 0.5 * 9.81
func aG(_ t: Double) -> Double { ampA * sin(2 * .pi * f * t) }
func vG(_ t: Double) -> Double { -ampA / (2 * .pi * f) * (cos(2 * .pi * f * t) - 1) }
func xG(_ t: Double) -> Double { -ampA / pow(2 * .pi * f, 2) * sin(2 * .pi * f * t) + ampA / (2 * .pi * f) * t }

enum Method { case kinematicFloor, inertialForce, none }

func trial(_ m: Method, seconds: Double, mass: Float, friction: Float, slender: Bool) -> (Float, Float, Float) {
    let v = ARView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
    let anchor = AnchorEntity(world: .zero)
    let root = Entity()
    var sim = PhysicsSimulationComponent()
    sim.gravity = [0, -9.81, 0]
    sim.solverIterations = .init(positionIterations: 16, velocityIterations: 8)
    root.components.set(sim)
    anchor.addChild(root)

    let mat = PhysicsMaterialResource.generate(staticFriction: friction, dynamicFriction: friction, restitution: 0.0)

    let fs = ShapeResource.generateBox(size: [8, 0.2, 8])
    let floor = ModelEntity(mesh: .generateBox(size: [8, 0.2, 8]))
    floor.components.set(CollisionComponent(shapes: [fs]))
    floor.components.set(PhysicsBodyComponent(massProperties: .default, material: mat,
                                              mode: m == .kinematicFloor ? .kinematic : .static))
    if m == .kinematicFloor { floor.components.set(PhysicsMotionComponent()) }
    floor.position = [0, -0.1, 0]
    root.addChild(floor)

    // slender block 0.3 x 1.8 x 0.4 (a wardrobe) or a cube
    let sz: SIMD3<Float> = slender ? [0.3, 1.8, 0.4] : [0.4, 0.4, 0.4]
    let bs = ShapeResource.generateBox(size: sz)
    let box = ModelEntity(mesh: .generateBox(size: sz))
    box.components.set(CollisionComponent(shapes: [bs]))
    var pb = PhysicsBodyComponent(shapes: [bs], mass: mass, material: mat, mode: .dynamic)
    pb.isAffectedByGravity = true
    pb.linearDamping = 0; pb.angularDamping = 0
    box.components.set(pb)
    box.components.set(PhysicsMotionComponent())
    box.position = [0, sz.y / 2 + 0.001, 0]
    root.addChild(box)

    v.scene.addAnchor(anchor)

    var t = 0.0
    var maxTilt: Float = 0
    var sub: (any Cancellable)? = nil
    sub = v.scene.subscribe(to: PhysicsSimulationEvents.WillSimulate.self) { e in
        switch m {
        case .kinematicFloor:
            floor.position = [Float(xG(t)), -0.1, 0]
            floor.components[PhysicsMotionComponent.self]?.linearVelocity = [Float(vG(t)), 0, 0]
        case .inertialForce:
            let a = Float(aG(t))
            box.addForce([-mass * a, 0, 0], relativeTo: nil)
        case .none: break
        }
        t += e.deltaTime
        let q = box.orientation(relativeTo: nil)
        let up = q.act(SIMD3<Float>(0, 1, 0))
        maxTilt = max(maxTilt, acos(min(1, up.y)) * 180 / .pi)
    }
    bag.append(sub!)

    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002)) }
    let p = box.position(relativeTo: nil)
    let fx = floor.position(relativeTo: nil).x
    return (p.x - fx, p.y, maxTilt)
}

for (name, m) in [("kinematicFloor", Method.kinematicFloor), ("inertialForce", Method.inertialForce)] {
    let r = trial(m, seconds: 4.0, mass: 60, friction: 0.4, slender: true)
    print(String(format: "%@ slender wardrobe: relX=%.4f m  y=%.4f  maxTilt=%.2f deg", name, r.0, r.1, r.2))
}
for (name, m) in [("kinematicFloor", Method.kinematicFloor), ("inertialForce", Method.inertialForce)] {
    let r = trial(m, seconds: 4.0, mass: 5, friction: 0.4, slender: false)
    print(String(format: "%@ cube: relX=%.4f m  y=%.4f  maxTilt=%.2f deg", name, r.0, r.1, r.2))
}
