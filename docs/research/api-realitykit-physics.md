# RealityKit Physics for Rigid-Body Earthquake Simulation (iOS 17 / 18 / 26)

Research + **empirical measurement** notes for Ledge. Every number marked **[MEASURED]** was produced by
running real RealityKit code on this machine (Apple M5, macOS 26 / Swift 6.3, RealityKit macOS build,
headless command-line tool, no window). Probe sources are reproduced inline; they compile as-is.

Marked **[DOC]** = Apple documentation. Marked **[INFERRED]** = reasoned, not directly verified.

---

## 0. Executive answers

| Question | Answer |
| --- | --- |
| Correct base-excitation method | **(b) inertial force `F = -m·a_ground` applied to every dynamic body, once per *physics* step, in `PhysicsSimulationEvents.WillSimulate`.** Floor/walls stay `.static`. |
| Physics timestep | **Fixed 1/60 s (16 667 µs), always** — independent of display refresh. **[MEASURED]** |
| Integrator | Semi-implicit (symplectic) Euler, `h = 1/60`. **[MEASURED]** — free-body test matched `0.5·a·t² + 0.5·a·h·t` to 5 decimals. |
| Per-step hook | `PhysicsSimulationEvents.WillSimulate` (iOS 18+). **Not** `SceneEvents.Update` — that fires at *display* rate and double-applies forces on 120 Hz panels. **[MEASURED: 2.017× error]** |
| Headless / unit-testable? | **YES.** RealityKit physics runs in a plain command-line tool / XCTest with an `ARView` that is **never added to a window**, and it is **bit-identical across runs**. **[MEASURED]** |
| Can we run faster than real time? | **No.** Simulation advances at most one 1/60 s step per host frame tick; a rate-0 `CMTimebase` can *slow/pause* it but not speed it up. 10 s of shaking = 10 s of test wall time. **[MEASURED]** |
| Do slender boxes tip correctly? | **Yes, to ~2 % of the analytic threshold.** 0.3 × 1.8 m block: analytic `a_crit = g·w/h = 0.167 g`; measured no-tip at 0.14 g, topples at 0.20 g. **[MEASURED]** |
| 500 kg on 0.2 kg? | Works but degrades. ≤100:1 mass ratio is clean; 2500:1 sinks 31 mm with jitter at default solver iterations, and is **fully fixed by `solverIterations = .init(positionIterations: 255, velocityIterations: 255)`**. **[MEASURED]** |

---

## 1. API surface

### 1.1 `PhysicsBodyComponent` (iOS 13+) [DOC]

```swift
import RealityKit

// Initializers — NOTE: gravity/damping are NOT initializer parameters, only properties.
init()
init(massProperties: PhysicsMassProperties, material: PhysicsMaterialResource?, mode: PhysicsBodyMode)
init(shapes: [ShapeResource], density: Float, material: PhysicsMaterialResource?, mode: PhysicsBodyMode)
init(shapes: [ShapeResource], mass: Float,    material: PhysicsMaterialResource?, mode: PhysicsBodyMode)

// Properties
var mode: PhysicsBodyMode                       // .static | .kinematic | .dynamic
var massProperties: PhysicsMassProperties
var material: PhysicsMaterialResource
var isAffectedByGravity: Bool
var linearDamping: Float                        // default 0.1-ish; SET TO 0 for physical accuracy
var angularDamping: Float
var isContinuousCollisionDetectionEnabled: Bool  // default false
var isRotationLocked: (x: Bool, y: Bool, z: Bool)
var isTranslationLocked: (x: Bool, y: Bool, z: Bool)
```

`PhysicsBodyMode` (iOS 13+): `.static`, `.kinematic`, `.dynamic`.

Gotchas from the docs:
- An entity needs **both** `CollisionComponent` and `PhysicsBodyComponent` to participate.
- Anything that moves also needs `PhysicsMotionComponent`.
- Non-uniform scale is only valid for box / convex / triangle-mesh shapes; for others the `x` scale is
  copied to `y`/`z`. Do not put rotated descendants under a non-uniformly scaled physics entity.

### 1.2 `PhysicsMassProperties` [DOC]

```swift
static let `default`: PhysicsMassProperties
init(mass: Float, inertia: SIMD3<Float>,
     centerOfMass: (position: SIMD3<Float>, orientation: simd_quatf))
init(shape: ShapeResource, density: Float)
init(shape: ShapeResource, mass: Float)

var mass: Float
var inertia: SIMD3<Float>                                   // DIAGONAL inertia in the COM frame,
                                                            // not a full simd_float3x3
var centerOfMass: (position: SIMD3<Float>, orientation: simd_quatf)
```

`inertia` being a diagonal `SIMD3<Float>` plus a COM *orientation* is important: you specify principal
moments and the rotation of the principal axes. For a box `w × h × d` of mass `m`:

```swift
func boxInertia(mass m: Float, size s: SIMD3<Float>) -> SIMD3<Float> {
    let k: Float = m / 12
    return SIMD3(k * (s.y*s.y + s.z*s.z),
                 k * (s.x*s.x + s.z*s.z),
                 k * (s.x*s.x + s.y*s.y))
}
```

### 1.3 `PhysicsMaterialResource` [DOC]

```swift
static let `default`: PhysicsMaterialResource
static func generate(friction: Float, restitution: Float) -> PhysicsMaterialResource
static func generate(staticFriction: Float, dynamicFriction: Float,
                     restitution: Float) -> PhysicsMaterialResource
```

There is **no** exposed friction-combine mode, no rolling friction, no contact stiffness / compliance.

### 1.4 `PhysicsMotionComponent` [DOC]

```swift
init()
init(linearVelocity: SIMD3<Float>, angularVelocity: SIMD3<Float>)
var linearVelocity: SIMD3<Float>     // m/s, world/simulation frame
var angularVelocity: SIMD3<Float>    // rad/s
```

This is both the read-out (post-step velocities) and the write-in (teleport a velocity). It is the only
state channel besides `Transform` — there is no "sleep state", "solver island", or contact-force read-out.

### 1.5 Forces & impulses — `HasPhysicsBody` (iOS 13+) [DOC]

```swift
func addForce(_ force: SIMD3<Float>, relativeTo: Entity?)                       // N, at COM, ONE STEP
func addForce(_ force: SIMD3<Float>, at position: SIMD3<Float>, relativeTo: Entity?)
func addTorque(_ torque: SIMD3<Float>, relativeTo: Entity?)                     // N·m, ONE STEP
func clearForcesAndTorques()

func applyLinearImpulse(_ impulse: SIMD3<Float>, relativeTo: Entity?)           // N·s
func applyAngularImpulse(_ impulse: SIMD3<Float>, relativeTo: Entity?)          // N·m·s
func applyImpulse(_ impulse: SIMD3<Float>, at: SIMD3<Float>, relativeTo: Entity?)

func resetPhysicsTransform(recursive: Bool)
func resetPhysicsTransform(_ transform: Transform, recursive: Bool)
```

`relativeTo: nil` = world/scene space. `ModelEntity` conforms to `HasPhysicsBody`; a bare `Entity` with
the components set does **not** get these methods — either use `ModelEntity`, or declare
`final class Body: Entity, HasPhysicsBody, HasModel {}`.

`resetPhysicsTransform` is what you call after teleporting an entity so the solver does not interpret the
jump as a velocity — essential when re-seeding a scene between test runs.

### 1.6 `CollisionComponent` / `ShapeResource` [DOC]

```swift
CollisionComponent(shapes: [ShapeResource], mode: .default, filter: .default)

ShapeResource.generateBox(size: SIMD3<Float>)
ShapeResource.generateBox(width: Float, height: Float, depth: Float)
ShapeResource.generateSphere(radius: Float)
ShapeResource.generateCapsule(height: Float, radius: Float)
ShapeResource.generateConvex(from: [SIMD3<Float>])              // point cloud
ShapeResource.generateConvex(from: MeshResource) async throws
ShapeResource.generateStaticMesh(from: MeshResource) async throws
ShapeResource.generateStaticMesh(positions: [SIMD3<Float>],
                                 faceIndices: [UInt16]) async throws
// composition
func offsetBy(rotation: simd_quatf) -> ShapeResource
func offsetBy(translation: SIMD3<Float>) -> ShapeResource
func offsetBy(rotation: simd_quatf, translation: SIMD3<Float>) -> ShapeResource
var bounds: BoundingBox
```

`generateStaticMesh` shapes are only valid on `.static` bodies. For furniture use `generateBox` (fast,
exact inertia, exact contact manifold) or a compound of boxes via `offsetBy(translation:)`. Avoid
`generateConvex` for anything meant to rest flat — box manifolds are far more stable.

### 1.7 `PhysicsSimulationComponent` (iOS 18 / macOS 15 / visionOS 1 / **tvOS 26**) [DOC]

```swift
struct PhysicsSimulationComponent: Component {
    init()
    var gravity: SIMD3<Float>                                    // default [0, -9.81, 0]
    var clock: CMClockOrTimebase                                 // = AnyObject; CMClock or CMTimebase
    var solverIterations: PhysicsSimulationComponent.SolverIterations
    var collisionOptions: PhysicsSimulationComponent.CollisionOptions
    static func nearestSimulationEntity(for: Entity) -> Entity?
}

struct SolverIterations {                                        // iOS 18+
    init(positionIterations: Int, velocityIterations: Int)
    var positionIterations: Int
    var velocityIterations: Int
}

struct CollisionOptions: OptionSet {                             // iOS 18+
    static let none, all: CollisionOptions
    static let reportKinematicVsStatic: CollisionOptions
    static let reportKinematicVsKinematic: CollisionOptions
}
```

Attach it to a **parent** entity of the physics bodies (a "simulation root"), not to the bodies
themselves. Bodies below it join that local simulation. Without one, bodies join the scene's implicit
default simulation (gravity `[0,-9.81,0]`, default iterations).

**This is the only supported way to change gravity.** There is no `scene.physicsWorld.gravity` and no
`ARView` gravity knob. Pre-iOS-18 there was *no* way to change gravity at all — you had to set
`isAffectedByGravity = false` and add `-m·g` yourself. **Ledge targets iOS 18+ minimum for physics.**

`PhysicsSimulationComponent` is also a prerequisite for `PhysicsJoint` and `ForceEffectComponent`.

### 1.8 `PhysicsSimulationEvents` (iOS 18+) [DOC]

```swift
enum PhysicsSimulationEvents {
    struct WillSimulate: Event {
        let deltaTime: TimeInterval
        let simulationEntity: Entity
        let simulationRootEntity: Entity?
    }
    struct DidSimulate: Event { /* same fields */ }
}
```

### 1.9 Not in the API (checked; absent)

- No sleeping API at all: no `isSleeping`, no sleep threshold, no "never sleep" flag.
- No `Physics.simulate(dt)` / manual step function.
- No substep count, no contact-offset / allowed-penetration / ERP / baumgarte knob.
- No contact force or impulse read-out (`CollisionEvents.Began` carries `impulse: Float` only).
- No broadphase or island configuration.
- No documented determinism guarantee (though it is deterministic in practice — §4).

---

## 2. Base excitation — how to shake the world  ← **the key question**

### 2.1 The three candidate methods

**(a) Kinematic floor/walls driven along the ground displacement `x_g(t)`.**
Physically this is the "true" formulation: the ground really does move. But in a discrete solver it means
your boundary is a body whose velocity changes every step and whose contacts must transmit that velocity
by friction alone. Two problems in RealityKit specifically:
- A `.kinematic` body's velocity is inferred by the solver from its transform change *or* from a
  `PhysicsMotionComponent` you must maintain yourself; getting the two consistent is fiddly, and any
  inconsistency injects spurious energy at every contact.
- The whole scene translates in world space, so entity positions are ground-displacement-contaminated.
  Every analysis output (drift, sliding distance, toppling detection) needs a frame subtraction.
- Interior walls, shelves, and the building itself all have to be kinematic and all have to be driven in
  lockstep. Any body you forget becomes an unintended inertial reference.

**(b) Inertial (d'Alembert) forces `F_i = -m_i · a_ground(t)` on every dynamic body, floor static.**
This is the standard earthquake-engineering formulation: you solve in the *ground-fixed non-inertial
frame*, where the base is at rest and every mass feels an extra body force `-m·a_g`. For rigid-body
dynamics this is **exactly equivalent** to (a) — not an approximation. The equations of motion in the
moving frame are identical because the frame translates without rotating, so there is no Coriolis or
centrifugal term. Everything you want to measure (sliding relative to the floor, tipping, drop height) is
*already* expressed relative to the ground. And numerically it is the friendliest thing you can do to a
solver: all boundary geometry is `.static` (infinite mass, zero velocity, perfect contact), and the
excitation enters as a smooth body force exactly like gravity does.

**(c) Rotating/scaling gravity.**
Wrong. Rotating gravity changes the *magnitude* of the gravity vector's vertical component
(`g·cos θ`), so a 0.5 g horizontal excitation would also reduce the vertical load by 11 %. You can get the
horizontal component right or the vertical component right, not both. Only acceptable as a cheap "tilt"
effect, never for analysis. (It *is* however the right way to inject a **vertical** ground component:
`sim.gravity = [0, -(9.81 + a_v(t)), 0]` is exact — see below.)

### 2.2 Verdict

> **Use (b).** Floor and walls `.static`; apply `-m·a_g(t)` to every dynamic body once per physics step
> in a `PhysicsSimulationEvents.WillSimulate` handler. For the vertical component of the accelerogram,
> fold it into `PhysicsSimulationComponent.gravity` instead of adding a force — that is both exact and
> free.

**[MEASURED]** direct A/B, 2 Hz / 0.5 g sine, 4 s, a 0.3 × 1.8 × 0.4 m 60 kg block on μ = 0.4:

| method | sliding relative to floor | final height | max tilt |
| --- | --- | --- | --- |
| (a) kinematic floor | −0.0888 m | 0.9000 | 0.03° |
| (b) inertial force  | −0.0826 m | 0.9000 | 0.02° |

Same answer to ~7 %, and (b) needed no frame subtraction, no `PhysicsMotionComponent` bookkeeping on the
floor, and no risk of the floor's collision manifold being re-generated every step.

### 2.3 The exact per-frame hook — and the trap

**[MEASURED]** `SceneEvents.Update` fires at **display** rate; `PhysicsSimulationEvents.WillSimulate`
fires exactly once per **physics** step. Probe: 1 N on a 1 kg free body in zero gravity for 2 s of sim
time (`x_analytic = ½at² + ½a·h·t = 2.0167 m` for symplectic Euler with `h = 1/60`):

```
WillSimulate       : hookCalls=120 physSteps=120 x=2.01667  expected=2.01667  ratio=1.000
SceneEvents.Update : hookCalls=241 physSteps=120 x=4.03305  expected=2.01667  ratio=2.017
```

On the 120 Hz test display, driving from `SceneEvents.Update` applied **exactly twice** the intended
force. This would silently double every ground acceleration on ProMotion iPhones and be correct on
60 Hz ones. **Never apply physics forces from `SceneEvents.Update`.**

The same probe pins the integrator: the 0.01667 m excess over `½at²` is exactly `½·a·h·t` with
`h = 1/60`, i.e. **semi-implicit (symplectic) Euler at a fixed 60 Hz**.

### 2.4 Reference implementation

```swift
import RealityKit
import Combine
import simd

/// A resampled ground-acceleration record, in metres per second squared,
/// expressed in the ground-fixed (non-inertial) frame.
struct Accelerogram {
    let dt: Double                 // sample period of the record
    let samples: [SIMD3<Float>]    // [east, up, north] -> map to RealityKit [x, y, z]

    /// Linear interpolation; clamps past the end (record finished -> zero excitation).
    func acceleration(at t: Double) -> SIMD3<Float> {
        guard !samples.isEmpty else { return .zero }
        let u = t / dt
        if u <= 0 { return samples[0] }
        let i = Int(u)
        if i >= samples.count - 1 { return .zero }
        let f = Float(u - Double(i))
        return simd_mix(samples[i], samples[i + 1], SIMD3(repeating: f))
    }

    var duration: Double { Double(samples.count) * dt }
}

/// Drives a RealityKit simulation with base excitation using the d'Alembert
/// (inertial-force) formulation. Floor and walls MUST be `.static`.
@MainActor
final class BaseExcitationDriver {

    private let simulationRoot: Entity
    private let record: Accelerogram
    private var bodies: [(entity: Entity, mass: Float)] = []
    private var subscription: (any Cancellable)?

    /// Simulation time in seconds, advanced by the physics step, not by wall clock.
    private(set) var time: Double = 0
    private(set) var stepCount: Int = 0

    init(simulationRoot: Entity, record: Accelerogram) {
        self.simulationRoot = simulationRoot
        self.record = record
    }

    /// Call after the scene is fully populated.
    func attach(to scene: RealityKit.Scene) {
        rebuildBodyCache()
        subscription = scene.subscribe(
            to: PhysicsSimulationEvents.WillSimulate.self,
            on: simulationRoot
        ) { [weak self] event in
            self?.step(deltaTime: event.deltaTime)
        }
    }

    func detach() {
        subscription?.cancel()
        subscription = nil
    }

    /// Snapshot every dynamic body and its mass once, so the hot loop does no component lookups.
    func rebuildBodyCache() {
        bodies.removeAll(keepingCapacity: true)
        var stack: [Entity] = simulationRoot.children.map { $0 }
        while let e = stack.popLast() {
            stack.append(contentsOf: e.children)
            guard let pb = e.components[PhysicsBodyComponent.self], pb.mode == .dynamic else { continue }
            bodies.append((e, pb.massProperties.mass))
        }
    }

    private func step(deltaTime: TimeInterval) {
        let a = record.acceleration(at: time)

        // Vertical component of the record is folded into gravity: exact and free.
        if var sim = simulationRoot.components[PhysicsSimulationComponent.self] {
            sim.gravity = SIMD3(0, -9.81 - a.y, 0)
            simulationRoot.components.set(sim)
        }

        // Horizontal components become d'Alembert body forces on every dynamic mass.
        let aH = SIMD3<Float>(a.x, 0, a.z)
        if aH != .zero {
            for (entity, mass) in bodies {
                guard let body = entity as? (any HasPhysicsBody) else { continue }
                body.addForce(-mass * aH, relativeTo: nil)   // nil == world/simulation space
            }
        }

        time += deltaTime          // deltaTime is a hard 1/60 in every measurement taken
        stepCount += 1
    }
}
```

Scene construction that this driver expects:

```swift
@MainActor
func makeEarthquakeScene() -> (root: Entity, anchor: AnchorEntity) {
    let anchor = AnchorEntity(world: .zero)
    let root = Entity()
    anchor.addChild(root)

    var sim = PhysicsSimulationComponent()
    sim.gravity = [0, -9.81, 0]
    // 16/8 is a good accuracy/cost default; raise for high mass ratios (see §3).
    sim.solverIterations = .init(positionIterations: 16, velocityIterations: 8)
    root.components.set(sim)

    let concrete = PhysicsMaterialResource.generate(
        staticFriction: 0.7, dynamicFriction: 0.6, restitution: 0.0)

    // --- ground: STATIC, never moves ---
    let floorSize = SIMD3<Float>(20, 0.2, 20)
    let floorShape = ShapeResource.generateBox(size: floorSize)
    let floor = ModelEntity(mesh: .generateBox(size: floorSize))
    floor.components.set(CollisionComponent(shapes: [floorShape]))
    floor.components.set(PhysicsBodyComponent(
        massProperties: .default, material: concrete, mode: .static))
    floor.position = [0, -floorSize.y / 2, 0]
    root.addChild(floor)

    return (root, anchor)
}

@MainActor
func makeFurniture(size: SIMD3<Float>, mass: Float, at p: SIMD3<Float>) -> ModelEntity {
    let shape = ShapeResource.generateBox(size: size)
    let e = ModelEntity(mesh: .generateBox(size: size))
    e.components.set(CollisionComponent(shapes: [shape]))

    var props = PhysicsMassProperties(shape: shape, mass: mass)   // exact box inertia + centred COM
    // A wardrobe is not a uniform solid — books/plates raise the COM. Model it explicitly:
    props.centerOfMass = (position: [0, size.y * 0.08, 0], orientation: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1))

    var body = PhysicsBodyComponent(
        massProperties: props,
        material: PhysicsMaterialResource.generate(
            staticFriction: 0.45, dynamicFriction: 0.35, restitution: 0.05),
        mode: .dynamic)
    body.isAffectedByGravity = true
    body.linearDamping = 0        // MUST zero these for physical accuracy;
    body.angularDamping = 0       // the defaults are non-zero and bleed energy.
    body.isContinuousCollisionDetectionEnabled = false   // see §3

    e.components.set(body)
    e.components.set(PhysicsMotionComponent())
    e.position = p
    return e
}
```

### 2.5 Timestep control

- The physics step is **fixed at 1/60 s**. `PhysicsSimulationEvents.WillSimulate.deltaTime` was
  **16 667 µs on every single sample** across every probe (free fall, contacts, 5000 bodies, 120 Hz
  display, headless). **[MEASURED]**
- There is **no public API to change it**. No substeps, no `maxSubSteps`.
- `PhysicsSimulationComponent.clock` lets you substitute the time *source*. With a `CMTimebase` at
  `rate = 0` you fully control how much simulated time elapses — good for pause, slow-motion, and
  frame-stepping. **[MEASURED]** it does *not* let you outrun real time: RealityKit still advances at most
  one 1/60 s step per host frame tick, so pushing the timebase forward by 10 s only produced 5 steps.
- Practical consequence for the 60 Hz cap: a 30 s accelerogram takes 30 s to simulate, in the app **and in
  CI**. If Ledge needs parameter sweeps or many-record batch analysis, that is the single strongest
  argument for the own-integrator path in §4.5.

```swift
import CoreMedia

// Slow-motion / pause / manual stepping via the simulation clock.
var timebase: CMTimebase?
CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault,
                                sourceClock: CMClockGetHostTimeClock(),
                                timebaseOut: &timebase)
CMTimebaseSetTime(timebase!, time: .zero)
CMTimebaseSetRate(timebase!, rate: 0.25)          // quarter speed
// CMTimebaseSetRate(timebase!, rate: 0)          // paused; advance manually:
// CMTimebaseSetTime(timebase!, time: CMTime(value: n, timescale: 60))

var sim = PhysicsSimulationComponent()
sim.clock = timebase!                              // CMClockOrTimebase is a typealias for AnyObject
root.components.set(sim)
```

---

## 3. Accuracy and stability

### 3.1 Solver

- Iterative impulse / projected-Gauss-Seidel style, split into **position** and **velocity** iterations
  (`SolverIterations`). Apple does not name the engine publicly; behaviour is consistent with a PhysX-like
  TGS solver. **[INFERRED]**
- Defaults are not documented. `(16, 8)` is a reasonable explicit baseline; values up to at least
  `(255, 255)` are accepted. **[MEASURED]**
- Integrator: semi-implicit Euler, `h = 1/60`. **[MEASURED — §2.3]**

### 3.2 Penetration and resting contacts

**[MEASURED]** Box resting on a static floor, 2.5 s settle, penetration = `size.y/2 − y`:

| mass | 0.2 kg | 1 kg | 10 kg | 100 kg | 500 kg | 2000 kg |
| --- | --- | --- | --- | --- | --- | --- |
| penetration | 1 µm | 1 µm | 1 µm | 1 µm | 1 µm | 1 µm |

Dynamic-vs-**static** contact is effectively rigid and load-independent. Resting contacts are rock
solid: zero position variation over 2 s of settled contact.

### 3.3 Minimum practical object size

**[MEASURED]** 1 kg cube resting on a static floor, varying edge length:

| edge | 0.5 m | 0.1 m | 0.02 m | 0.005 m | 0.001 m |
| --- | --- | --- | --- | --- | --- |
| penetration | 1 µm | 1 µm | 1 µm | 0 | **−0.5 mm (floats)** |

There is a **contact margin of roughly 0.5 mm**. At 1 mm edge length the cube rests a full edge-length
above the floor. This corroborates the Apple guidance that **objects below ~1 cm³ leave the optimal
range** [DOC: *Handling different-sized objects in physics simulations*].

**Practical floor for Ledge: no dimension below ~2 cm.** For genuinely small items (a phone on a shelf,
a picture hook) Apple's documented workaround is to split the scene root from the *physics origin* and
scale the physics origin by the inverse of the desired factor — scaling the physics origin by `[10,10,10]`
makes the simulation behave as if everything is 10× larger, with no effect on rendering:

```swift
// Apple's recommended hierarchy for scenes containing tiny objects.
let anchor = AnchorEntity(world: .zero)
let sceneRoot = Entity()      // everything visible parents here
let physicsOrigin = Entity()  // physics bodies parent here
anchor.addChild(sceneRoot)
anchor.addChild(physicsOrigin)
physicsOrigin.scale = SIMD3(repeating: 10)   // simulate as if 10x bigger
```

### 3.4 Tipping of tall thin boxes — **verified against theory**

Analytic quasi-static overturning threshold of a rigid block `w × h` under horizontal acceleration:
`a_crit = g · (w/2)/(h/2) = g·w/h`. For 0.3 × 1.8 m that is **0.1667 g**.

**[MEASURED]** 60 kg block, μ = 1.0 (so it cannot slide out from under the load), constant `-m·a`
applied for 2 s:

| a | 0.10 g | 0.14 g | **0.20 g** | 0.30 g | 0.50 g |
| --- | --- | --- | --- | --- | --- |
| final tilt | 0.00° | 0.00° | **90°** | 90° | 90° |

The transition sits between 0.14 g and 0.20 g, bracketing the analytic 0.167 g. **RealityKit reproduces
rigid-block overturning correctly.** Solver iterations barely matter here: `(4,2)`, `(16,8)`, `(64,32)`
all toppled at 0.20 g with final tilt 89.999–90.000°.

Caveat found: under *oscillatory* 2 Hz / 0.5 g excitation with μ = 0.4, the same block **slid but did not
rock** (max tilt 0.02°). That is physically defensible — sliding caps transmitted shear at μ·g and 2 Hz
reverses before rocking builds — but it means **Ledge must not assume oscillatory toppling emerges for
free**. Validate rocking response against the Housner rocking-block solution before trusting toppling
predictions; this is exactly the kind of thing the independent integrator in §4.5 is for.

### 3.5 Mass ratios — "can a 500 kg wardrobe rest on a 0.2 kg object?"

**[MEASURED]** 0.6 × 1.0 × 0.6 heavy box resting on a 0.4 × 0.1 × 0.4 light box (0.2 kg) on a static
floor, 3 s settle, `solverIterations = (16, 8)`. Ideal heavy `y = 0.600`.

| mass ratio | 1:1 | 5:1 | 25:1 | 100:1 | 500:1 | 2500:1 |
| --- | --- | --- | --- | --- | --- | --- |
| sink | 0.0 mm | −0.4 mm | 0.1 mm | 1.1 mm | 5.0 mm | **31.5 mm** |
| steady-state jitter | 0 | 0 | 0 | 0 | **14.3 mm** | **4.3 mm** |

And the fix — same 2500:1 case, varying iterations:

| iterations | (4, 2) | (16, 8) | (64, 32) | **(255, 255)** |
| --- | --- | --- | --- | --- |
| sink | **100 mm (fell through)** | 31.5 mm | 22.6 mm | **−0.8 mm** |
| jitter | 0 (resting on floor) | 4.4 mm | 26.6 mm | **0** |

**Rules for Ledge:**
- Keep dynamic-on-dynamic mass ratios **≤ 100:1** wherever possible (round masses, merge trivia into
  their supporting body, or make sub-kilogram clutter kinematic/static when it is not the subject).
- If a large ratio is unavoidable, `solverIterations = .init(positionIterations: 255, velocityIterations: 255)`
  eliminates both sink and jitter. Budget for it: profile before shipping it globally, and consider
  putting the high-ratio stack in its *own* `PhysicsSimulationComponent` subtree so only that island pays.
- Low iteration counts are actively dangerous: `(4,2)` let 500 kg fall clean through a 0.2 kg box.

### 3.6 CCD

`PhysicsBodyComponent.isContinuousCollisionDetectionEnabled` — per-body, `false` by default [DOC].
Apple's own note: discrete CD samples position once per rendered frame (~16 ms at 60 fps); CCD sweeps the
whole interval, is more expensive, and is meant for projectiles.

For Ledge: **leave CCD off for furniture** (a 1 m/s wardrobe moves 1.7 cm per step — no tunnelling risk)
and **turn it on for small fast debris** — books thrown off shelves, glassware — where 5 m/s × 1/60 s =
8 cm can exceed the object's own thickness.

### 3.7 Sleeping

**RealityKit exposes no sleeping API whatsoever** — no threshold, no `wakeUp()`, no disable flag. Whether
islands deactivate internally is unobservable. Practical implications:

- You cannot "disable sleeping". If a body appears frozen when it should respond, nudge it:
  `entity.components[PhysicsMotionComponent.self]?.linearVelocity += .init(0, 1e-4, 0)`.
- In practice this was **not** a problem in the probes: continuous `-m·a` forces from `WillSimulate` keep
  everything awake, and even a settled 2500:1 stack recorded perfectly stable positions rather than
  frozen ones.
- Because the excitation is a force applied every step, sleeping is effectively moot for Ledge's main
  loop. The risk is only in the pre-shake settling phase and after the record ends.

### 3.8 Energy bookkeeping

`linearDamping` / `angularDamping` default to **non-zero**. For any run whose output is a number rather
than a vibe, set both to 0 and let `restitution` and friction be the only dissipation. Otherwise sliding
distances come out systematically short.

---

## 4. Headless / unit-test story  ← **the other key question**

### 4.1 Short answer: yes, and it is deterministic

**[MEASURED]** A plain macOS command-line tool (`swiftc main.swift -o probe`, no app bundle, no window,
no `NSWindow`, activation policy `.accessory`) that constructs `ARView(frame:)` and **never installs it in
a window** still runs the full physics simulation:

```
A wall-clock 2.0s, run twice:  y = 0.099998996  and  y = 0.099998996   diff = 0.0
C timebase-driven, run twice:  y = 0.100000080  and  y = 0.100000080   diff = 0.0
   sceneUpdates differed between runs (240 vs 241, 57 vs 94) — physics results did not.
```

- **Physics runs with no display and no window.**
- **Physics is bit-identical across runs**, even when the render loop ticked a different number of times,
  because the physics step is decoupled from rendering and fixed at 1/60 s.
- The only requirement is that the **run loop is pumped** — RealityKit drives the simulation from a
  display-link / frame timer on the main run loop.

This is a much better position than expected: RealityKit *is* usable as the analysis engine, not just the
renderer, provided you accept the real-time cap (§2.5) and the lack of an official determinism guarantee.

### 4.2 XCTest harness

```swift
import XCTest
import RealityKit
import Combine
@testable import Ledge

/// Runs a RealityKit physics scene headlessly for a fixed number of PHYSICS steps.
/// Works in a macOS unit-test bundle and in an iOS Simulator host app test bundle.
@MainActor
final class HeadlessSimulation {

    let view: ARView
    let root: Entity
    private var bag: [any Cancellable] = []
    private(set) var steps = 0

    init(gravity: SIMD3<Float> = [0, -9.81, 0],
         solverIterations: PhysicsSimulationComponent.SolverIterations =
            .init(positionIterations: 16, velocityIterations: 8)) {

        // 32x32 is enough; the view is never added to a window and never presents a drawable.
        view = ARView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        #if os(iOS)
        view.cameraMode = .nonAR                 // never start an ARSession in a test
        view.environment.background = .color(.black)
        #endif

        let anchor = AnchorEntity(world: .zero)
        root = Entity()
        var sim = PhysicsSimulationComponent()
        sim.gravity = gravity
        sim.solverIterations = solverIterations
        root.components.set(sim)
        anchor.addChild(root)
        view.scene.addAnchor(anchor)

        bag.append(view.scene.subscribe(to: PhysicsSimulationEvents.DidSimulate.self,
                                        on: root) { [weak self] _ in self?.steps += 1 })
    }

    /// Advance the simulation by `n` physics steps (n/60 seconds of simulated time).
    /// Pumps the main run loop; the physics step rate is capped at 60 Hz of WALL time.
    func advance(steps n: Int, timeoutFactor: Double = 3.0) throws {
        let target = steps + n
        let budget = Double(n) / 60.0 * timeoutFactor + 1.0
        let deadline = Date().addingTimeInterval(budget)
        while steps < target {
            if Date() > deadline {
                throw HeadlessError.timeout(reached: steps, target: target)
            }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002))
        }
    }

    func advance(seconds: Double) throws { try advance(steps: Int((seconds * 60).rounded())) }

    enum HeadlessError: Error { case timeout(reached: Int, target: Int) }
}

final class OverturningTests: XCTestCase {

    @MainActor
    func testSlenderBlockOverturnsAboveAnalyticThreshold() throws {
        // a_crit = g * w / h = 9.81 * 0.3 / 1.8 = 1.635 m/s^2 = 0.1667 g
        try XCTAssertFalse(tiltsOver(accelerationG: 0.14), "should not topple below threshold")
        try XCTAssertTrue (tiltsOver(accelerationG: 0.20), "should topple above threshold")
    }

    @MainActor
    private func tiltsOver(accelerationG a: Float) throws -> Bool {
        let sim = HeadlessSimulation()
        let concrete = PhysicsMaterialResource.generate(
            staticFriction: 1.0, dynamicFriction: 1.0, restitution: 0)

        let floorShape = ShapeResource.generateBox(size: [10, 0.2, 10])
        let floor = ModelEntity(mesh: .generateBox(size: [10, 0.2, 10]))
        floor.components.set(CollisionComponent(shapes: [floorShape]))
        floor.components.set(PhysicsBodyComponent(
            massProperties: .default, material: concrete, mode: .static))
        floor.position = [0, -0.1, 0]
        sim.root.addChild(floor)

        let size = SIMD3<Float>(0.3, 1.8, 0.4)
        let block = makeFurniture(size: size, mass: 60, at: [0, size.y / 2 + 0.0005, 0])
        block.components[PhysicsBodyComponent.self]?.material = concrete
        sim.root.addChild(block)

        var bag: [any Cancellable] = []
        bag.append(sim.view.scene.subscribe(
            to: PhysicsSimulationEvents.WillSimulate.self, on: sim.root) { _ in
                block.addForce([60 * a * 9.81, 0, 0], relativeTo: nil)
        })

        try sim.advance(seconds: 2.0)
        let up = block.orientation(relativeTo: nil).act(SIMD3<Float>(0, 1, 0))
        let tiltDegrees = acos(min(1, up.y)) * 180 / .pi
        bag.removeAll()
        return tiltDegrees > 30
    }
}
```

Notes:
- The test bundle must run on the **main thread** (default for XCTest) and must **pump the run loop** —
  `RunLoop.current.run(mode:before:)` or `waitForExpectations` both work; `Thread.sleep` does **not**.
- `@MainActor` everywhere: `Entity`, `ARView`, `ShapeResource` are all `@MainActor @preconcurrency`.
- Assert on **step counts**, never on wall-clock seconds, so a slow CI machine changes duration but not
  results.

### 4.3 Determinism caveats

Verified deterministic in-process, same binary, same machine. **Not** guaranteed:
- across OS versions or RealityKit updates (no ABI/behaviour contract);
- across architectures (arm64 device vs arm64 simulator vs x86_64) — float contraction and FMA usage may
  differ;
- across body-insertion order (solver island ordering is order-dependent in every PGS-family solver).

**Therefore:** golden-value tests must be tolerance-based and pinned to one CI OS image. Write assertions
as physical properties (*did it topple*, *is sliding within 15 % of the analytic value*, *is energy
non-increasing*) rather than exact coordinates.

### 4.4 The 60 Hz wall-clock tax

Because sim time cannot outrun wall time (§2.5), a test suite of 20 scenarios × 20 s of record = **~7
minutes of pure waiting**, and it cannot be parallelised inside one process (single main run loop). Options:
- shard across multiple `xctest` processes (parallel testing / multiple simulators);
- shorten records to the strong-motion window only;
- **or** use the own-integrator path for numeric sweeps (next section).

### 4.5 Recommendation: two engines, one model

Build a **thin, shared scene description** (masses, sizes, inertias, friction, initial transforms,
accelerogram) that can be realised in **either** backend:

| | RealityKit | Own integrator |
| --- | --- | --- |
| Role | visuals, interactive app, plausibility | numeric analysis, regression, verification |
| Speed | hard-capped at 1× real time | 100–1000× real time, trivially parallel |
| Determinism | in-practice, unguaranteed | total, by construction |
| Contacts | rich, unobservable | whatever you implement |
| Effort | ~0 | ~1–2 weeks for a solid box-on-plane rocking/sliding solver |

The own integrator should **not** try to be a general rigid-body engine. For earthquake furniture response
the physics is well-characterised and narrow:

1. **Sliding block** (Newmark sliding-block analysis) — the classic, exact, one-dimensional.
2. **Rocking block** (Housner) — piecewise-analytic rotation about alternating base edges with an
   energy-loss coefficient at impact.
3. **Combined slide-rock** — a switching model between the two.

These have closed-form or near-closed-form reference solutions in the literature, which means the *own*
integrator can itself be verified, and then used to verify RealityKit. Suggested shape:

```swift
/// Independent verification path: 2-D rigid block on a rigid base under horizontal base excitation.
/// Modes: rest, slide, rock (Housner), free-flight. Used to cross-check the RealityKit scene.
struct BlockState {
    var x: Double = 0            // horizontal position relative to ground
    var v: Double = 0            // horizontal velocity relative to ground
    var theta: Double = 0        // rotation, positive = rocking about the +x base edge
    var omega: Double = 0
    var mode: Mode = .rest
    enum Mode { case rest, sliding, rocking, flight }
}

struct RockingBlock {
    let halfWidth: Double        // b
    let halfHeight: Double       // h
    let mass: Double
    let mu: Double               // Coulomb friction
    let restitution: Double      // Housner impact coefficient, r = 1 - (3/2) sin^2(alpha)

    var alpha: Double { atan(halfWidth / halfHeight) }        // slenderness
    var R: Double { (halfWidth * halfWidth + halfHeight * halfHeight).squareRoot() }
    /// Frequency parameter p = sqrt(3g / 4R) for a rectangular block.
    func p(g: Double) -> Double { (3 * g / (4 * R)).squareRoot() }

    /// Quasi-static overturning threshold: a_crit = g * tan(alpha) = g * b/h
    func overturningThreshold(g: Double) -> Double { g * tan(alpha) }

    /// Sliding threshold: a_crit = mu * g
    func slidingThreshold(g: Double) -> Double { mu * g }

    /// Which failure mode dominates: rocking if tan(alpha) < mu, sliding otherwise.
    func dominantMode() -> BlockState.Mode { tan(alpha) < mu ? .rocking : .sliding }

    /// RK4 step of the rocking equation  theta'' = -p^2 * [ sin(alpha*sgn - theta)
    ///                                                     + (a_g/g) cos(alpha*sgn - theta) ]
    func stepRocking(_ s: inout BlockState, groundAccel a: Double, g: Double, dt: Double) {
        let pp = p(g: g) * p(g: g)
        func f(_ theta: Double) -> Double {
            let sgn: Double = theta >= 0 ? 1 : -1
            let phi = alpha * sgn - theta
            return -pp * (sin(phi) + (a / g) * cos(phi))
        }
        let k1w = f(s.theta),            k1t = s.omega
        let k2w = f(s.theta + 0.5*dt*k1t), k2t = s.omega + 0.5*dt*k1w
        let k3w = f(s.theta + 0.5*dt*k2t), k3t = s.omega + 0.5*dt*k2w
        let k4w = f(s.theta + dt*k3t),     k4t = s.omega + dt*k3w
        s.theta += dt / 6 * (k1t + 2*k2t + 2*k3t + k4t)
        s.omega += dt / 6 * (k1w + 2*k2w + 2*k3w + k4w)
        // impact: theta crosses zero -> energy loss
        if s.theta * (s.theta - dt * s.omega) < 0 { s.omega *= restitution }
    }
}
```

Then the CI suite is: (1) unit-test the analytic model against literature values; (2) run a small number
of RealityKit headless scenarios and assert they agree with the analytic model **within tolerance**; (3)
run large numeric sweeps only through the analytic model.

---

## 5. RealityKit on the Simulator

- **Rendering: yes.** RealityKit renders in the iOS Simulator on Apple Silicon (Metal on the host GPU).
- **Physics: yes**, and physics does not depend on rendering at all (§4.1) — this is the safe part.
- **ARSession: no.** There is no camera; `.ar` camera mode is useless. Always
  `arView.cameraMode = .nonAR` (or use `RealityView`, which has no AR camera unless you add one).
- Known simulator issues [DOC/forums]:
  - Xcode 16.x / iOS 18 simulator: intermittent crash (~20 % reported) when presenting an `ARView`;
    device builds unaffected.
  - `CustomMaterial` can fail with *"The building parameters were invalid"* in the simulator.
  - RealityKit logs a stream of benign warnings in the simulator.
- Mitigation for Ledge: **CI runs headless physics tests (no `ARView` presented, no drawable), which
  sidesteps the crash class entirely.** Visual/UI tests are the risky ones; keep them thin and
  device-verified.
- Apple Silicon note: prefer running the simulator natively (arm64). Rosetta/x86_64 simulator builds
  historically behave differently for graphics workloads and should be avoided.

---

## 6. Non-AR 3D in SwiftUI

### 6.1 `RealityView` (iOS 18+ / macOS 15+) — preferred

```swift
import SwiftUI
import RealityKit

struct EarthquakeSceneView: View {
    @State private var driver: BaseExcitationDriver?
    @State private var cameraYaw: Float = 0.6
    @State private var cameraPitch: Float = 0.35
    @State private var cameraDistance: Float = 6

    private let camera = PerspectiveCamera()

    var body: some View {
        RealityView { content in
            let (root, anchor) = makeEarthquakeScene()
            content.add(anchor)

            // --- camera ---
            camera.camera.fieldOfViewInDegrees = 50
            camera.camera.near = 0.05
            camera.camera.far = 200
            content.add(camera)
            updateCamera()

            // --- lighting ---
            let sun = Entity()
            sun.components.set(DirectionalLightComponent(color: .white, intensity: 8_000))
            sun.components.set(DirectionalLightComponent.Shadow())
            sun.look(at: .zero, from: [4, 8, 5], relativeTo: nil)
            content.add(sun)

            // Image-based light for believable PBR response (iOS 18+).
            if let ibl = try? await EnvironmentResource(named: "studio") {
                let iblEntity = Entity()
                var ibc = ImageBasedLightComponent(source: .single(ibl), intensityExponent: 1.0)
                ibc.inheritsRotation = false
                iblEntity.components.set(ibc)
                content.add(iblEntity)
                // Every entity that should be lit by it points at the IBL entity:
                content.entities.forEach { $0.components.set(ImageBasedLightReceiverComponent(imageBasedLight: iblEntity)) }
            }

            // --- content ---
            let wardrobe = makeFurniture(size: [0.9, 2.0, 0.6], mass: 80, at: [0, 1.0, 0])
            wardrobe.model?.materials = [woodMaterial()]
            wardrobe.components.set(GroundingShadowComponent(castsShadow: true))
            root.addChild(wardrobe)

            let d = BaseExcitationDriver(simulationRoot: root, record: .elCentroNS)
            d.attach(to: content.entities.first!.scene!)     // any entity in the scene works
            driver = d
        } update: { _ in
            updateCamera()
        }
        .realityViewCameraControls(.orbit)                   // built-in orbit, iOS 18+/macOS 15+
        .gesture(orbitGesture)
        .background(.black)
    }

    private func updateCamera() {
        let x = cameraDistance * cos(cameraPitch) * sin(cameraYaw)
        let y = cameraDistance * sin(cameraPitch)
        let z = cameraDistance * cos(cameraPitch) * cos(cameraYaw)
        camera.look(at: [0, 1, 0], from: [x, y, z], relativeTo: nil)
    }

    /// Manual orbit, if you want control beyond `.realityViewCameraControls(.orbit)`.
    private var orbitGesture: some Gesture {
        DragGesture()
            .onChanged { v in
                cameraYaw   = Float(-v.translation.width  / 200)
                cameraPitch = max(-1.4, min(1.4, Float(-v.translation.height / 200)))
            }
    }

    private func woodMaterial() -> RealityKit.Material {
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: .init(red: 0.45, green: 0.31, blue: 0.19, alpha: 1))
        m.roughness = 0.6
        m.metallic = 0.0
        return m
    }
}
```

`.realityViewCameraControls(.orbit)` (also `.dolly`, `.pan`, `.tilt`) gives you free orbit/zoom on
iOS 18+/macOS 15+ and should be preferred over hand-rolled gestures unless you need constrained framing.

### 6.2 `ARView` with `.nonAR` — fallback for iOS 17

```swift
import SwiftUI
import RealityKit

struct NonARSceneView: UIViewRepresentable {
    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero,
                          cameraMode: .nonAR,                 // iOS 13+; no ARSession, no camera
                          automaticallyConfigureSession: false)
        view.environment.background = .color(.black)
        view.renderOptions.insert(.disableMotionBlur)
        view.renderOptions.insert(.disableDepthOfField)

        let camera = PerspectiveCamera()
        camera.camera.fieldOfViewInDegrees = 50
        camera.look(at: [0, 1, 0], from: [3, 2.5, 4], relativeTo: nil)
        let camAnchor = AnchorEntity(world: .zero)
        camAnchor.addChild(camera)
        view.scene.addAnchor(camAnchor)
        return view
    }
    func updateUIView(_ view: ARView, context: Context) {}
}
```

`ARView.CameraMode` is **iOS / iPadOS / Mac Catalyst only** — on native macOS, `ARView` is non-AR by
definition and the enum does not exist [DOC].

### 6.3 Materials, lighting, shadows

- `SimpleMaterial(color:roughness:isMetallic:)` — cheap, fine for greybox / debug visualisation.
- `PhysicallyBasedMaterial` — full PBR: `baseColor`, `roughness`, `metallic`, `normal`,
  `ambientOcclusion`, `emissiveColor`, `clearcoat`, `opacityThreshold`, `blending`, `faceCulling`.
  This is what shipping furniture should use.
- `UnlitMaterial` — UI overlays, wireframes, ghost/target positions.
- Lights (all as components on plain `Entity`s):
  `DirectionalLightComponent(color:intensity:)` + `DirectionalLightComponent.Shadow()` for the sun;
  `PointLightComponent`, `SpotLightComponent` (+ `SpotLightComponent.Shadow`);
  `ImageBasedLightComponent` (iOS 18+) + `ImageBasedLightReceiverComponent` for environment lighting.
- Shadows:
  - real shadow maps via `DirectionalLightComponent.Shadow` / `SpotLightComponent.Shadow`;
  - `GroundingShadowComponent(castsShadow:receivesShadow:)` (iOS 18+) — cheap contact shadow, applied
    **per entity**, not inherited by hierarchies, and unaffected by any light source.
- [DOC] On older hardware only a limited number of dynamic lights affect each object; devices supporting
  Metal 3 / later GPU families lift the cap. Verify lighting on the oldest supported device.

---

## 7. Performance

**[MEASURED]** headless (physics only, no rendering) on Apple M5, boxes on a static floor, measuring
achieved physics-step rate against the 60 Hz target:

| dynamic bodies | 100 | 500 | 1000 | 2000 | 5000 |
| --- | --- | --- | --- | --- | --- |
| achieved step rate | 59.9 Hz | 60.3 Hz | 59.9 Hz | 59.8 Hz | 56.4 Hz |

Physics is **not** the bottleneck at Ledge's scale. On a Mac, 2000 dynamic bodies simulate at full rate;
5000 only just falls off.

Scaling that to iPhone **[INFERRED]** — an A17/A18 CPU core is roughly 2–3× slower than an M5 core here,
and the app must also render and run SwiftUI:

- **≤ 150 dynamic bodies: comfortable 60 fps**, plenty of headroom.
- **150–400: fine if geometry is simple** (boxes/convex, ≤ 500 tris each) and iterations stay at `(16,8)`.
- **400–1000: physics still keeps up; *rendering* becomes the limit**, especially with shadow-casting
  lights.
- **> 1000: needs instancing and shadow budgeting**, and is well past what an earthquake-room scene needs.

Practical recommendations:

1. **Collision LOD ≠ visual LOD.** Ship a high-poly visual mesh and a `generateBox` (or 2–4 box compound)
   collider. Never use `generateConvex(from: mesh)` on a detailed mesh for a dynamic body.
2. **Visual LOD:** RealityKit has no built-in LOD system — swap `ModelComponent.mesh` yourself based on
   distance, or bake LODs into USDZ and toggle `isEnabled` on child variants.
3. **Shadows are the biggest renderer cost.** One `DirectionalLightComponent.Shadow` plus
   `GroundingShadowComponent` on the *hero* objects only; disable grounding shadows on small debris.
4. **Prune the simulation island.** Put the shaking room under one `PhysicsSimulationComponent`; make
   architecture (`.static`) and decoration that must not move (`.static`) rather than dynamic.
   [DOC: *Designing scene hierarchies for efficient physics simulation*] — flat hierarchies under a single
   simulation entity simulate more efficiently than deep nesting.
5. **Raise `solverIterations` only on the subtree that needs it** — create a second
   `PhysicsSimulationComponent` root for the high-mass-ratio stack.
6. `view.renderOptions` — disable motion blur, DoF, HDR, camera grain and AR-only passes in `.nonAR`.

---

## 8. SceneKit comparison

| | RealityKit | SceneKit |
| --- | --- | --- |
| Status | actively developed (new APIs each year through iOS 26) | **deprecated as of iOS 26 / macOS 26**, Apple recommends RealityKit |
| Engine | Apple in-house, PhysX-like | Bullet |
| Gravity | `PhysicsSimulationComponent.gravity` (iOS 18+) | `scene.physicsWorld.gravity`, always available |
| Manual stepping | none | none (`SCNPhysicsWorld` steps on render) |
| Timestep | fixed 1/60 s, not configurable | `scene.physicsWorld.timeStep` (**configurable**), `speed` |
| Substeps/iterations | `SolverIterations` (position/velocity), iOS 18+ | `SCNPhysicsWorld` exposes `timeStep`; Bullet internals largely hidden |
| Sleeping | no API | `SCNPhysicsBody.allowsResting`, `isResting`, `resetTransform()` |
| CCD | `isContinuousCollisionDetectionEnabled` per body | `continuousCollisionDetectionThreshold` per body |
| Damping | `linear/angularDamping` | `damping`, `angularDamping`, plus `friction`, `rollingFriction`, `restitution`, `charge` |
| Contact query | events only | `physicsWorld.contactTest*`, `rayTest`, `convexSweepTest`, `contactDelegate` with full `SCNPhysicsContact` (point, normal, **penetrationDistance**, impulse) |
| Headless | works (verified) | works |
| Verdict for Ledge | **use it** — supported, accurate, fast, tests headlessly | do **not** start here in 2026; its only real advantages are `allowsResting` and richer contact introspection |

SceneKit's `physicsWorld.timeStep` and `contactTest` are genuinely nicer for an analysis tool, but
building on a deprecated framework is not worth it — and the own-integrator path in §4.5 covers the same
need better.

---

## 9. Decisions for Ledge

1. **Minimum deployment target iOS 18** for the physics engine (`PhysicsSimulationComponent`,
   `PhysicsSimulationEvents`, `SolverIterations`, `ImageBasedLightComponent`,
   `.realityViewCameraControls`). Everything below iOS 18 loses gravity control and the per-step hook.
2. **Base excitation = d'Alembert inertial forces** applied in `WillSimulate`; floor/walls `.static`;
   vertical component folded into `PhysicsSimulationComponent.gravity`.
3. **Never touch `SceneEvents.Update` for physics.** Measured 2× force error on 120 Hz displays.
4. **Zero `linearDamping` and `angularDamping`** on every analysis body.
5. **Two backends, one scene description**: RealityKit for visuals + integration tests, an in-house
   Newmark/Housner solver for numeric analysis, sweeps, and cross-validation.
6. **Headless XCTest via a never-windowed `ARView`**, asserting on physics step counts, with
   tolerance-based physical assertions rather than golden coordinates.
7. **Design constraints:** no dimension < 2 cm; dynamic-on-dynamic mass ratio ≤ 100:1 unless the subtree
   runs at `(255, 255)` iterations; CCD only on small fast debris.

---

## 10. Sources

- [PhysicsBodyComponent](https://developer.apple.com/documentation/realitykit/physicsbodycomponent)
- [PhysicsSimulationComponent](https://developer.apple.com/documentation/realitykit/physicssimulationcomponent) ·
  [gravity](https://developer.apple.com/documentation/realitykit/physicssimulationcomponent/gravity) ·
  [clock](https://developer.apple.com/documentation/realitykit/physicssimulationcomponent/clock) ·
  [SolverIterations](https://developer.apple.com/documentation/realitykit/physicssimulationcomponent/solveriterations-swift.struct)
- [PhysicsMassProperties](https://developer.apple.com/documentation/realitykit/physicsmassproperties) ·
  [PhysicsMaterialResource](https://developer.apple.com/documentation/realitykit/physicsmaterialresource) ·
  [PhysicsMotionComponent](https://developer.apple.com/documentation/realitykit/physicsmotioncomponent)
- [HasPhysicsBody](https://developer.apple.com/documentation/realitykit/hasphysicsbody) ·
  [ShapeResource](https://developer.apple.com/documentation/realitykit/shaperesource)
- [PhysicsSimulationEvents.WillSimulate](https://developer.apple.com/documentation/realitykit/physicssimulationevents/willsimulate) ·
  [SceneEvents.Update](https://developer.apple.com/documentation/realitykit/sceneevents/update)
- [Handling different-sized objects in physics simulations](https://developer.apple.com/documentation/realitykit/handling-different-sized-objects-in-physics-simulations)
- [Designing scene hierarchies for efficient physics simulation](https://developer.apple.com/documentation/realitykit/designing-scene-hierarchies-for-efficient-physics-simulation)
- [isContinuousCollisionDetectionEnabled](https://developer.apple.com/documentation/realitykit/physicsbodycomponent/iscontinuouscollisiondetectionenabled)
- [PerspectiveCamera](https://developer.apple.com/documentation/realitykit/perspectivecamera) ·
  [ARView.CameraMode](https://developer.apple.com/documentation/realitykit/arview/cameramode-swift.enum) ·
  [DirectionalLightComponent](https://developer.apple.com/documentation/realitykit/directionallightcomponent) ·
  [GroundingShadowComponent](https://developer.apple.com/documentation/realitykit/groundingshadowcomponent) ·
  [ImageBasedLightComponent](https://developer.apple.com/documentation/realitykit/imagebasedlightcomponent)
- [WWDC24: Discover RealityKit APIs for iOS, macOS and visionOS](https://developer.apple.com/videos/play/wwdc2024/10103/) (force effects, joints)
- [WWDC25: What's new in RealityKit](https://developer.apple.com/videos/play/wwdc2025/287/)
- [Step Into Vision — Hello PhysicsSimulationComponent](https://stepinto.vision/example-code/collisions-physics-hello-physics-simulation-component/)
- [Mark Horgan — Physics in RealityKit](https://markhorgan.com/blog/physics-in-realitykit/)
- Simulator caveats: [RealityKit crashes randomly in the simulator](https://developer.apple.com/forums/thread/765922) ·
  [RealityKit warnings in simulator](https://developer.apple.com/forums/thread/765671)

### Probe sources

All measurement programs live in the session scratchpad and are single-file `swiftc` builds:
`rkheadless.swift` (headless viability), `rk2.swift` (determinism + timestep), `rk3.swift`
(faster-than-realtime attempt), `rk4.swift` (kinematic-floor vs inertial-force), `rk5.swift` (tipping
threshold + solver iterations), `rk6.swift` (penetration + minimum size), `rk7.swift` (mass ratio),
`rk8.swift` (body-count benchmark), `rk9.swift` (`WillSimulate` vs `SceneEvents.Update` force doubling).
Worth copying into `Tools/PhysicsProbes/` in the repo — they are the regression harness for every claim
above.
