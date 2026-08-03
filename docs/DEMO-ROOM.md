# The investor demo apartment (S-22)

A pre-built, photoreal recreation of one specific apartment, with a scripted capture →
reconstruction → explore → earthquake flow. It exists to show what the product feels like,
on a laptop or a phone, with no cloud and no scanning.

It is deliberately **not** general. It reconstructs one room, from one video, and every
number in it is hand-measured. Nothing here is a step toward the real pipeline — that is
`docs/handoff/CLOUD-PIPELINE.md`.

---

## Running it

```bash
./scripts/build.sh
xcrun simctl install booted /private/tmp/ledge-dd/Build/Products/Debug-iphonesimulator/Ledge.app
xcrun simctl launch booted ai.skarmy.Ledge -ledgeScreen demo
```

Debug-only launch arguments jump straight to any point in the flow, which is what you want
when rehearsing or when iterating on how the room looks:

| Argument | Effect |
|---|---|
| `-ledgeScreen demo` | The flow from the top (intro card) |
| `-ledgeDemoPhase review` | Straight to the walkthrough video |
| `-ledgeDemoPhase generating` | Straight to the reconstruction animation |
| `-ledgeDemoPhase explore` | Straight into the finished room |
| `-ledgeDemoPhase shake` | Into the room with the earthquake already running |
| `-ledgeDemoMode orbit \| walk \| plan` | Which camera mode to land in |

```bash
xcrun simctl launch booted ai.skarmy.Ledge \
    -ledgeScreen demo -ledgeDemoPhase explore -ledgeDemoMode plan
```

**The whole flow is reachable by tapping** — the arguments are a shortcut, not a
requirement. `Start a scan` → video plays → `Use this scan` → reconstruction → the room.

---

## The five beats

1. **Intro** — one button.
2. **Review** — the real 10-second walkthrough plays, looping, with a coverage summary.
3. **Reconstruction** — a ~7 s scripted animation naming the work a real pipeline would do.
   It does not claim to be doing it live. The room is genuinely being assembled underneath
   (see *Build time* below), so the last step keeps spinning until it is ready.
4. **Explore** — three camera modes, tap any object to name it.
5. **Earthquake** — pick an intensity, watch it, read what moved.

---

## Why the room is authored rather than reconstructed

The obvious approach — run structure-from-motion or Gaussian splatting on the video — was
tried and does not work on this footage, and would not have met the brief even if it had.

**Measured:** COLMAP on 122 frames extracted at 12 fps registered **2 of them**. The clip is
ten seconds of fast handheld walking with heavy motion blur; there is not enough
well-conditioned parallax to solve. The database and log are reproducible with:

```bash
colmap feature_extractor --database_path db.db --image_path images --ImageReader.single_camera 1
colmap exhaustive_matcher --database_path db.db
colmap mapper --database_path db.db --image_path images --output_path sparse
```

**Structural, not just quality:** even a perfect reconstruction would be a single fused
surface. The demo requires every object to be independently movable so the earthquake can
throw it, and requires the room to look right from a top-down view the camera never
visited. A splat gives neither. Photogrammetry was the wrong tool for this job, not a tool
used badly.

So the apartment is modelled: real metric geometry, PBR materials, runtime IBL. It looks
correct from every angle because it *is* geometry, and every object is separable because
each one was authored separately.

### How the dimensions were fixed

Scaled against fixtures of known size in the footage — a 762 mm slide-in range, a 600 mm
dishwasher, 610 mm base cabinets, 920 mm counters, an 863 × 2032 mm entry door — and the
rest of the plan follows from the camera's traverse. Everything lives in
`Scene/ApartmentPlan.swift`; change a number there and it propagates everywhere.

These are *plausible* dimensions for this apartment, not surveyed ones. Do not quote them
as accuracy evidence for the product.

---

## Layout

```
Ledge/Features/DemoRoom/
├── Geometry/
│   ├── MeshBuilder.swift     MeshAccumulator, Xf, Mesh (box/lathe/extrude/frame), ear clipping
│   └── Profiles.swift        enum Outline — circle, roundedRect, superellipse, pebble, splines
├── Materials/
│   ├── TextureFactory.swift  Seeded value noise, fBm, raster + normal-map helpers
│   ├── DemoMaterials.swift   The material library, and MapRenderer which rasterises it
│   └── EnvironmentFactory.swift  Synthesised equirect IBL matching this room's windows
├── Scene/
│   ├── ApartmentPlan.swift   enum Plan — the single source of truth for every dimension
│   ├── DemoProp.swift        DemoProp / DemoPart / DemoModule
│   ├── ApartmentScene.swift  Entities, physics, lighting, the dollhouse cutaway
│   ├── ShellModule.swift     Floor, ceiling, walls, baseboards, column, glazing, city backdrop
│   ├── KitchenModule.swift   Cabinetry, counters, appliances, hood, track lighting
│   ├── DiningModule.swift    Island, bar chairs, round table, chairs, tableware
│   └── LivingModule.swift    Sofa, coffee table, armchair, rug, shelf, lamps, artwork
├── Camera/DemoCameraRig.swift   DemoCameraMode + DemoCameraPose + how a pose is applied
├── Sim/
│   ├── DemoQuake.swift          The earthquake driver
│   ├── MaterialProperties.swift What each prop is made of — density, brittleness, fracture
│   ├── Breakage.swift           Impulse-triggered shatter: intact mesh → shards
│   └── DemoAudio.swift          Procedurally synthesised rumble, impacts and breaks
└── UI/
    ├── DemoRoomModel.swift   Phase machine, scene lifecycle, per-frame tick
    ├── DemoFlowView.swift    Intro, video review, reconstruction animation
    ├── DemoExplorerView.swift  Chrome: camera controls, quake HUD, results
    ├── DemoRealityView.swift   ARView host — scene, camera, tick, gestures, post-process
    └── PostProcess.metal + PostProcessPipeline.swift  Bloom, tone mapping, grade, grain
```

This room is now used by two screens. The self-contained S-22 flow described in this
document is one; the other is the **Add Room** tab (`Features/AddRoom/`), which wraps the
same `DemoRoomModel` in the consumer path — name the room, open a real camera, replace the
feed with the bundled walkthrough, reconstruct, explore, shake, and read a structured
report. See *The Add Room flow* below.

Outside those two directories the only changes are the shell wiring: a `demoRoom` case in
`Router.Route`, an `addRoom` case in `LedgeTab` with its own navigation stack, the
`Router.setTabRootImmersive(_:for:)` mechanism that lets a tab *root* stand the tab bar
down, and the `LaunchArguments` cases for both.

**`Core/Model`, `Core/Physics`, `Core/Seismic` and `Core/Risk` are untouched.**

---

## Three things worth understanding before changing it

### 1. The dollhouse cutaway

A closed room cannot be orbited from outside — the camera ends up above the ceiling looking
at a lid. In orbit mode `ApartmentScene.applyCutaway` hides the ceiling and any wall whose
outward normal faces the camera. Walk mode keeps the shell intact, because being enclosed
is the point of standing inside it.

**Anything attached to a wall must be listed in `envelopeNormals`** — windows, the entry
door, the exterior backdrops, and wall art. A hung picture that is not listed stays behind
when its wall is culled and floats in mid-air. That bug happened twice.

### 2. The room shakes at the camera, not in the world

Physics runs in the **ground frame**: floor and walls never move, and each loose object is
excited by the d'Alembert force −m·a(t). That is the same base-excitation formulation
`EarthquakeSimulator` uses for the real product, so the demo does not contradict the app's
own physics.

To make the room *look* like it is shaking, `DemoCameraPose.shakeOffset` displaces the
camera by −d(t). On screen the whole room translates while loose objects additionally slide
and topple relative to it. One subtraction buys the entire effect.

The excitation comes from the real `AccelerogramSynthesizer` — Clough–Penzien filtered
noise under a Jennings–Housner–Tsai envelope, scaled to the selected intensity's
representative PGA. When someone asks what the shaking is based on, there is a real answer.

### 3. The room is settled before it is shown, and colliders are declared where it matters

Props are authored to touch: a range sits in a cabinet run, a dishwasher fills a gap. Box
colliders taken straight from that geometry overlap their neighbours, and the solver
resolves the overlap by firing the appliances across the room on the first frame.

**Loose props are dynamic from the moment the room exists**, not from the moment the quake
starts. They used to be kinematic in between, and a kinematic body has neither gravity nor
contacts — so nothing was ever *resting* on anything, and the first frame of the earthquake
was also the first frame of gravity. `ApartmentScene.beginSettling()` now waits for the
scene to go live, gives the solver 1.6 s, and `freezeSettledPose()` takes the result as the
room's rest pose. Anything that leaves the room during that window is put back and
**complained about in the console**, because an escape is always a collider bug.

Four guards, in the order you should reach for them:

- **Declared colliders.** `DemoProp.colliderBoxes` takes boxes verbatim, with no inset —
  the author already knows where the plank face is, and `ColliderBox.surface(top:)` puts
  the top face exactly at `top`. This is what turns shelf boards into places you can stand
  things on instead of one solid slab. Declared for the shelving, the tables, the counters,
  the range, the sink, the floor, the baseboard and the wall cabinets.
- **Inferred colliders** (everything else) are shrunk by 14 mm sideways and at the top, but
  **never at the bottom** — a prop's underside is the face it stands on, and insetting it
  left every object resting 14 mm inside its own support.
- `builtIn` pins the captive appliances — dishwasher, microwave, hood, slide-in range —
  and `.mounted` art is static, because a picture's collider necessarily intersects its
  wall. Making art fall convincingly needs a constraint, not a rigid body.
- `DemoQuake.settleGrace` (0.35 s) ignores displacement while the solver settles. It used
  to be 0.85 s, which mattered when the settle happened at quake start; now the room is
  pre-settled and the grace only has to cover the kinematic→dynamic switch. Left long, the
  first things off the shelf at MMI IX were credited to the settle and never reported.

**The worst bug this room has had was a single inferred bounding box.** The wall cabinets
are one prop, and their box was the union of the shallow banks over the counter (from
1.46 m) and the deep box over the fridge (from 1.88 m) — so it reached down to 1.46 m
across the full 740 mm depth, straight through the top 350 mm of a 1.82 m fridge. Settling
under gravity fired a 120 kg appliance across the apartment, where it flattened the ladder
shelving and a bar stool on the way past and left twelve objects hanging in mid-air. Every
one of those looked like a separate bug and none of them were. `AddRoomTests` pins the
arithmetic; the console warning is what would catch the next one.

If you add a prop that ends up embedded in another, these are the dials.

---

## Build time

The room is procedurally textured at launch: ~20 maps of seeded fBm, rasterised on a
background thread by `MapRenderer`, then uploaded on the main actor.

**Currently ~5 s from launch to rendered room in a Debug build** (measured, iPhone 17 Pro
simulator). It was ~45 s before the maps were dropped to 256–384 px; they tile, so the
resolution cost a lot and bought very little. Release is substantially faster again.

The build starts when the demo screen appears — *not* when the reconstruction animation
starts — so it is already finished by the time anyone taps through the video. If you raise
the texture resolutions, re-measure; the reconstruction animation is ~7 s and the room must
be ready before it ends.

---

## Making it look like a photograph rather than a render

The first version of this room was correct and lifeless — the standard untreated-PBR look.
Four things fixed most of that, in rough order of how much each bought:

1. **Post-processing.** Bloom, filmic (ACES) tone mapping, a warm-shadow / cool-highlight
   grade, a gentle vignette, a trace of lateral chromatic aberration and *animated film
   grain*. Grain is worth far more than its subtlety suggests: perfectly clean pixels are
   the strongest "this is CG" signal there is. Bloom is the single biggest win — the lamps,
   the under-cabinet LEDs and the window backdrop all bleed slightly.

   This is why the room is hosted in `DemoRealityView` (an `ARView` in `.nonAR` mode)
   rather than in SwiftUI's `RealityView`: `renderCallbacks.postProcess` exists only on
   `ARView`. Three points about that file are load-bearing. The callback is installed from
   the first rendered frame, not from `makeUIView` — the setter reaches into a renderer
   that does not exist yet and traps if you are early. The `ARView` has to be handed the
   room's own IBL explicitly, because `RealityView` supplies a default environment and an
   `ARView` does not. And the frame is premultiplied, since the room draws over a
   transparent background so the backdrop gradient shows through the cutaway — so the
   grade divides alpha out and multiplies it back, or every warm term leaks onto the
   backdrop as a haze.

   Every term is a field on `PostProcessSettings`, and `-ledgePostFX off` renders the
   frame ungraded, which is the only honest way to judge a change to the grade.
2. **Clearcoat.** Every varnished, glazed or lacquered surface in a real room has a second
   specular lobe over its diffuse base — floor varnish, quartz polish, tile glaze. Without
   it those surfaces read as painted card. This is now on the oak floor, the quartz, the
   backsplash, the cabinet fronts and the leather.
3. **Sheen.** Retroreflection at grazing angles. It is the entire character of velvet and
   wool, and it is why the sofa now reads as upholstery instead of as a navy box.
4. **Environment contrast.** In a real interior the glazing is one to two orders of
   magnitude brighter than the wall next to it. The synthesised IBL originally had a
   window only 1.6× the wall, which gave every polished surface nothing worth reflecting.
   An 8-bit equirect cannot go above 1.0, so the contrast is bought by pushing everything
   that is not a window *down* instead.

Plus ambient-occlusion maps in the plank seams and tile grout, and traffic wear in the
floor's roughness — a floor with one uniform roughness reads as a material sample rather
than as a floor someone lives on.

**What is still missing, and would be the next wins:** object-to-object ambient occlusion
(RealityKit has no SSAO, and the directional shadow map only covers direct light), and
bevelled edges — most geometry here meets at a hard 90°, and real edges catch a highlight.

## Breaking things

`MaterialProperties.swift` records what every prop is made of. Read the header: this is
**authored ground truth, not inference.** These objects were modelled by hand from known
materials, so "what is it made of" is a fact in the scene file exactly like its dimensions
are. Nothing is estimated from the video.

That distinction matters because it is the honest answer to the *GaussianProperty*
question. That paper (arXiv:2412.11258, argued in full in `CAMERA-SCAN.md` §1) labels
materials on an already-reconstructed Gaussian scene; it builds no geometry, recovers no
scale, and its mass estimates carry roughly 160% typical error against this app's ±30%.
For a **pre-built** demo, inference would be strictly worse than the ground truth we
already have. The useful idea from that line of work — per-object physical properties
driving behaviour — is exactly what this file provides, without the error bars.

Fracture thresholds are stored as **specific impulse (N·s per kg)** rather than absolute,
because brittle failure of geometrically similar objects is governed by impact *speed*, not
by mass: a heavy tumbler and a light one break in the same fall. Since J = m·Δv·(1 + e),
dividing out the mass leaves a threshold that reads directly as a critical impact speed.

What a prop is made of is resolved in three tiers by `MaterialAssignment`: the authored
`byPropID` table, then a keyword rule over the prop's id **and** display name, then the
category. Order inside the keyword tier is load-bearing in a way that bit us: a word naming
a *substance* beats a word naming a *shape*. "Vase" is a shape and most vases are glass, so
it is a glass keyword — but the three vases on the shelving are named *terracotta*,
*stoneware* and *clay*, and with the shape tier first all three shattered bright and
transparent. Both callers must pass the name; there is deliberately no id-only overload,
because dropping the name let the analysis report a different material from the one the
user watched break.

`Breakage.swift` watches for two independent triggers — a `CollisionEvents.Updated` above
the material's threshold, and a prop losing more than its specific impulse of speed in one
step — so the feature cannot become dead code again if one path stops firing. The estimate
is finite-differenced from the prop's own world transform, which needs no component: the
original implementation read `PhysicsMotionComponent`, and `setPhysicsActive(false)`
removed that component and never put it back, so every estimate fell through to a dead
fallback and **nothing in the room could break at all.** `setPhysicsActive(true)` now
restores it.

When a prop breaks, the intact model is hidden and the piece is replaced by generated
tapered wedges carrying the parent's velocity — RealityKit has no fracture; this is
substitution. Shards are enrolled in the room's IBL (created after `applyImageBasedLight`,
without which they read as flat grey chips), they **never despawn** — they freeze to static
bodies after 4.5 s and are cleared only by `reset()`, because the debris is the evidence
the results sheet is about — and the whole room is capped at **240 live shards**. Over
budget, an object gets fewer and larger pieces before any eviction happens. Only brittle
materials break; a sofa must never shatter.

## Sound

All synthesised at runtime in `DemoAudio.swift` — **no audio files ship**, which sidesteps
licensing entirely and keeps the bundle small. Low-frequency filtered noise for the rumble,
its amplitude driven from `DemoQuake.currentAccelerationG` so it swells and fades with the
actual accelerogram rather than looping; damped low sines for heavy impacts; and one
parameterised fracture model — crack decay, brightness, modal range, scatter density —
giving four genuinely different break cues. Thin stemware rings highest and scatters
longest, a bottle is blunter and shorter, porcelain is a clack with a note in it, and
stoneware barely rings. The cue is chosen from `material.breakCue` **inside `shatter()`**,
the same call that spawns the pieces, so picture and sound cannot desync. Variation is
seeded from the prop id, so repeats differ but the demo is identical every run.

## The Add Room flow

`Features/AddRoom/` is the consumer path over the same room, and it is the front door of the
product rather than a demo harness: a user names a room, films it, watches it get built,
shakes it, reads its report, and finds it waiting on the Rooms tab afterwards.

It lives at a tab root and switches on `AddRoomFlowModel.Step` rather than pushing, because
every step replaces the last and the built room has to survive from the moment it exists
until the user leaves — a `NavigationStack` keeping the camera and the reconstruction alive
underneath it would hold a camera session and a few hundred megabytes of textures for
nothing.

| Step | Screen | Notes |
|---|---|---|
| `naming` | `AddRoomNameView` | The only step with no room and no camera, and the only one that keeps the tab bar |
| `capturing` | `GuidedCaptureView` | A real `AVCaptureSession` with a guided panorama coach, and the one place the walkthrough clip can be injected |
| `processing` | `AddRoomProcessingView` | ~10 s, and it *waits* for the room rather than pretending — it finishes when the script and the build have both landed |
| `exploring` / `shaking` | `DemoExplorerView` | The room, shared with S-22. The room is written to the library the moment this step is reached |
| `analysis` | `RoomAnalysisView` | Layered **over** the explorer, never swapped for it: removing the explorer would dismantle the `ARView` and re-synthesise the IBL on the way back |

### 1. The tab

`Add Room` is the middle of the shell's three tabs (`plus.viewfinder`). The shell keeps all
three tab roots mounted so switching tabs preserves state — which means this whole flow
exists from launch whether or not anyone is looking at it. That is why the naming screen's
text field takes first responder from an `isActive` flag rather than from `onAppear`: under
`onAppear` it grabbed the keyboard during cold launch and raised it over the Rooms
dashboard, on every single launch, before anyone had touched anything.

### 2. Naming the room

One field, four chips, one primary action. Nothing else is asked — building type, floor and
construction year all matter to the physics, and all of them are asked later or defaulted,
because a form between a new user and the thing they came to see is a form they close.

An empty name is allowed and falls back to "Living room" everywhere it is displayed. The
name is not decoration: it becomes the room's library card, the report's title, the pill on
the viewfinder, and (through `AddRoomExport.kind(for:)`) the room kind — so "Main bedroom"
saves as a bedroom and "Nook" saves as `.other` rather than as a guess.

The CTA is a docked bar in a `VStack`, **not** a `safeAreaInset` on the scroller. That is a
scar: `safeAreaInset` reduces a view's safe-area *metadata* without shrinking its frame, and
the shell supplies the tab bar as its own bottom inset, so a nested inset was allowed to sit
in the region the outer one had reserved. The button rendered underneath the tab bar. The
shell now composes the tab bar as a real column too, for the same reason — it had already
cost the report screen its "Back to the room" button once.

### 3. The guided capture

A real `AVCaptureSession`, a reticle, a record control with the sweep drawn round it, and a
coaching pill that is literally S-09's `ScanCoachingPill` with S-09's vocabulary.

Coverage is **accumulated absolute yaw** from `CMMotionManager`, not elapsed time: standing
still fills nothing, and turning back on yourself still counts as work done. Where there is
no gyroscope — the Simulator, every `#Preview` — it falls back to elapsed time against a
fixed sweep duration, because a frozen progress ring makes the screen look broken.

With no camera at all the viewfinder is a calm ink backdrop with the purple bloomed through
it. That is not a degraded state; it is how this screen is developed and screenshotted,
since the Simulator has no camera.

### 4. "Load Demo Room" — the injection

One quiet text button at the bottom of the capture screen. Tapping it **replaces the live
camera feed with a bundled video of a walkthrough of an apartment**, cropped to fill, muted,
played exactly once — and then removes itself from the tree permanently.

Everything above it carries on behaving as it did, because every reading on the screen is
derived from whichever source is live: the timer counts off the clip's playhead, the ring
fills off the clip's progress, the coach advances through its beats. Nothing on screen says
"demo" once the button is gone.

**Be clear about what this is.** It is an injection. The room the user ends up standing in
is the hand-authored Bristol Street apartment described in the rest of this document — it is
not reconstructed from those frames, and no frame of that video is looked at by anything.
The clip and the room are two independent artefacts that happen to depict the same flat.
`AddRoomFlowModel.usedDemoInjection` records that it happened, rather than hiding it.

**To point it at a different clip, edit one line.** In
`Features/AddRoom/CaptureCoachModel.swift`:

```swift
// ── ONE LINE TO EDIT ────────────────────────────────────────────────
static let current: DemoCaptureSource = .bundled
// ────────────────────────────────────────────────────────────────────
```

`.bundled` is `Resources/DemoRoomScan.mp4`. Swap it for
`.remote(URL(string: "https://…/clip.mp4")!)` and nothing else in the app changes — not the
model, not the layer, not the chrome — because `AVPlayer` treats a file URL and an HTTP URL
identically. A remote clip simply starts a beat later while the first range is fetched.

When the clip runs out it stops on its last frame; it never loops, because a viewfinder that
rewinds itself is the loudest possible tell that the footage is canned. A *pixel-frozen*
image is the second loudest, so at the same moment the chrome switches from a pulsing red
REC dot to a stopped indicator reading "Recorded 0:10", and the held frame keeps drifting
very slightly the way a hand-held phone does. Neither failure mode, and no loop.

### 5. Processing

`AddRoomProcessingView` runs a five-stage checklist over an assembling wireframe for a
minimum of ten seconds, and does not finish until `DemoRoomModel.isSceneReady` is true. The
build itself was kicked off when the *camera* opened, not when this screen appeared —
`AddRoomFlowModel.beginCapture()` starts it — which is the whole reason this can be a
ten-second animation rather than a ten-second wait.

### 6. The analysis

`RoomAnalysisModel` turns the finished quake into a structured report: a 0–100 room score
(higher is safer), a "Move these first" section, a "Also worth doing" section, what held up,
and a provenance block.

The numbers are **measured, not authored**. Displacement is each prop's settled transform
minus its rest transform. "Within reach of somewhere you sit or stand" is real geometry
against a list of sit and stand points built from `Plan` — and a seat is never within reach
of itself. What an object was standing on is found geometrically, by matching its rest pose
against every other prop's collider span, so the report says "sitting on the quartz
countertop, 0.92 m up" or "sitting on the ladder shelving, 2.19 m up" rather than asserting
that everything in the flat was on the floor.

The score itself is presentation policy and says so on screen, in a provenance block that
carries the Clough–Penzien / Worden / FEMA citations. `RiskEngine` is *not* run — the demo
has no `ScannedObject`s to feed it — and the screen says that rather than implying an
ensemble it did not compute.

Peak ground acceleration is quoted in one notation, `0.47 g`, on the picker, the results
sheet and the report, and it is the record's own peak rather than the largest value a render
frame happened to land on.

### 7. Saving

The room is written to `RoomStore` the first time the `exploring` step is reached, by
`AddRoomExport.room(named:from:)`. It becomes an ordinary `ScannedRoom`: four wall surfaces
from `Plan`, and one `ScannedObject` per movable prop carrying its settled placement, its
collider extents, its authored mass and the height of whatever it was standing on. From then
on the library card, the room detail and the delete all work on it the way they work on
anything else.

What it is **not** is a scan of the user's own room, and the record does not claim to be one:
provenance is `.scanner` at 0.7 confidence — the geometry the app produced — never
`.cloudVision`, which would put an "Identified by Ledge" badge on values a person typed into
a Swift file.

### Launch arguments

| Argument | Effect |
|---|---|
| `-ledgeScreen addRoom` | The Add Room tab, at the naming step |
| `-ledgeAddRoomStep naming \| capturing \| processing \| exploring \| analysis` | Straight to a step (implies `-ledgeScreen addRoom`) |

`analysis` runs an MMI VIII earthquake first and waits for it to finish, because a report of
an earthquake that has not happened is an empty page. `shaking` is deliberately **not**
offered: the quake belongs to the explorer's controls, and landing in a still room while
claiming to be shaking would be a lie. Use `-ledgeDemoPhase shake` for that.

---

## Known limits

These are honest gaps, not oversights to be surprised by later.

- **A saved room is the demo apartment, not the user's room.** Add Room writes a real
  `ScannedRoom` to `RoomStore` and it behaves like any other room afterwards — but its
  objects are the hand-authored apartment's, because that is what was built. Nothing about
  the user's actual room is measured anywhere in this flow.
- **Running the flow twice saves two rooms with the same name.** There is no dedupe. That is
  the honest behaviour — two scans of the same room are two scans — but it does mean a
  demo run several times in a row stacks up identically-named cards.
- **The report shares as text, not as a PDF.** `Core/Report` builds from a `ScannedRoom` and
  a `RoomAssessment`, and this hand-authored apartment has neither. Rather than fabricate
  them, `ShareLink` shares `RoomAnalysisModel.shareText` — the same findings, sections and
  citations in plain text.

- **Objects on a movable table ride with it instead of sliding on it.** Base excitation
  applies −m·a to every loose body, so a vase on the coffee table and the coffee table
  itself are handed the same acceleration; the pair only separates once one of them breaks
  friction with what *it* is standing on. At MMI VIII the coffee table and everything on it
  move 4 cm together and nothing leaves the tabletop. It is the formulation being applied
  consistently rather than a bug, but it is not what an 0.47 g shake does to a tabletop.
- **The same intensity does not give the same result twice.** The accelerogram is seeded and
  identical every run, but RealityKit's solver is not deterministic and the frame timing
  varies, so counts move by a few objects between runs. Do not rehearse narration against
  exact numbers.
- **MMI IX is not strictly worse than MMI VIII.** More things shift, but which large pieces
  come over is chaotic — the ladder shelving has toppled at VIII and stayed up at IX. The
  ramp is not monotone and should not be presented as one.
- **Objects interpenetrate after the quake.** A chair driven into the shelving stays there.
  Resolving it needs continuous contact against the final resting poses, which the demo does
  not run.
- **Some props read as their construction rather than as objects.** The glassware is a milky
  faceted shell with no refraction, the brass dish is an open ring, and a toppled table lamp
  comes apart into shade, bulb and column. All three are authoring fidelity, not physics.
- **The explorer's controls cover the bottom third of the viewport.** Worst in Plan, where
  the mode picker, the intensity picker and the CTA sit over the living zone of the plan.
- **Wall art does not fall.** Pinned, for the collider reason above.
- **The intensity picker offers MMI VI–IX.** X is reachable in code but the room is not
  authored for that much motion and objects tunnel.
- **First-person has no collision.** The walker is clamped to the room's bounding box, so
  it will pass through furniture. It cannot leave the apartment.
- **The plan view is perspective, not orthographic.** RealityKit ships no orthographic
  camera; there is mild convergence at the edges.
- **The city backdrop is drawn, not photographed.** The reference frames were too blurry to
  crop usefully. It is an emissive painted skyline, which reads correctly through glass.
- **Dimensions are inferred, not surveyed.** See above.
- **`LaunchArguments` is `#if DEBUG`.** A TestFlight or Release build ignores every
  argument in the table above. The tap-through flow still works; the shortcuts do not.
