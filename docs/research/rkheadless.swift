import AppKit
import RealityKit
import Foundation

// Headless-ish RealityKit physics probe on macOS.
// Question: does physics advance in an ARView that is (a) never added to a window,
// (b) added to an offscreen window?

func makeScene(_ view: ARView) -> ModelEntity {
    let anchor = AnchorEntity(world: .zero)

    let floor = ModelEntity(mesh: .generateBox(size: [4, 0.1, 4]))
    floor.components.set(CollisionComponent(shapes: [.generateBox(size: [4, 0.1, 4])]))
    floor.components.set(PhysicsBodyComponent(massProperties: .default, material: nil, mode: .static))
    floor.position = [0, -0.05, 0]
    anchor.addChild(floor)

    let box = ModelEntity(mesh: .generateBox(size: 0.2))
    box.components.set(CollisionComponent(shapes: [.generateBox(size: [0.2, 0.2, 0.2])]))
    var pb = PhysicsBodyComponent(shapes: [.generateBox(size: [0.2, 0.2, 0.2])], mass: 1.0, material: nil, mode: .dynamic)
    pb.isAffectedByGravity = true
    box.components.set(pb)
    box.components.set(PhysicsMotionComponent())
    box.position = [0, 2.0, 0]
    anchor.addChild(box)

    view.scene.addAnchor(anchor)
    return box
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// Case A: view never in a window
let v1 = ARView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
let b1 = makeScene(v1)
var frames = 0
_ = v1.scene.subscribe(to: SceneEvents.Update.self) { _ in frames += 1 }

let deadline = Date().addingTimeInterval(1.5)
while Date() < deadline { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
print("A no-window: y=\(b1.position(relativeTo: nil).y) updates=\(frames)")

// Case B: offscreen window
let win = NSWindow(contentRect: NSRect(x: -5000, y: -5000, width: 200, height: 200),
                   styleMask: [.titled], backing: .buffered, defer: false)
let v2 = ARView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
win.contentView = v2
win.orderBack(nil)
let b2 = makeScene(v2)
var frames2 = 0
_ = v2.scene.subscribe(to: SceneEvents.Update.self) { _ in frames2 += 1 }
let d2 = Date().addingTimeInterval(1.5)
while Date() < d2 { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
print("B offscreen window: y=\(b2.position(relativeTo: nil).y) updates=\(frames2)")
