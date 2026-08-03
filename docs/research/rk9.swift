import AppKit
import RealityKit
import Foundation
import Combine
var bag: [any Cancellable] = []
let app = NSApplication.shared; app.setActivationPolicy(.accessory)

// Free body in zero gravity, constant force 1 N on 1 kg => a = 1 m/s^2, x = 0.5*t^2
enum Hook { case sceneUpdate, willSimulate }
func probe(_ h: Hook, seconds: Double) {
    let v = ARView(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
    let anchor = AnchorEntity(world: .zero); let root = Entity()
    var sim = PhysicsSimulationComponent(); sim.gravity = .zero
    root.components.set(sim); anchor.addChild(root)
    let bs = ShapeResource.generateBox(size: [0.2, 0.2, 0.2])
    let b = ModelEntity(mesh: .generateBox(size: 0.2))
    b.components.set(CollisionComponent(shapes: [bs]))
    var pb = PhysicsBodyComponent(shapes: [bs], mass: 1, material: nil, mode: .dynamic)
    pb.isAffectedByGravity = false; pb.linearDamping = 0
    b.components.set(pb); b.components.set(PhysicsMotionComponent())
    root.addChild(b); v.scene.addAnchor(anchor)

    var nUpd = 0, nSim = 0
    switch h {
    case .sceneUpdate:
        bag.append(v.scene.subscribe(to: SceneEvents.Update.self) { _ in nUpd += 1; b.addForce([1,0,0], relativeTo: nil) })
    case .willSimulate:
        bag.append(v.scene.subscribe(to: PhysicsSimulationEvents.WillSimulate.self) { _ in nUpd += 1; b.addForce([1,0,0], relativeTo: nil) })
    }
    bag.append(v.scene.subscribe(to: PhysicsSimulationEvents.DidSimulate.self) { _ in nSim += 1 })
    let dl = Date().addingTimeInterval(seconds)
    while Date() < dl { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002)) }
    let simT = Double(nSim) / 60.0
    let expected = 0.5 * 1.0 * simT * simT
    let x = Double(b.position(relativeTo: nil).x)
    print(String(format: "%@: hookCalls=%d physSteps=%d simTime=%.3f x=%.5f expected=%.5f ratio=%.3f",
                 h == .sceneUpdate ? "SceneEvents.Update " : "WillSimulate       ", nUpd, nSim, simT, x, expected, x/expected))
}
probe(.willSimulate, seconds: 2.0)
probe(.sceneUpdate, seconds: 2.0)
