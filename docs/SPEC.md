# Ledge — Implementation Specification

**Status:** Authoritative. This document is the contract. Where it conflicts with a research document, this document wins; where it is silent, the research documents in `docs/research/` are binding.

**Target:** iOS **18.0+**, Xcode 26, Swift 6 (strict concurrency = `complete`), SwiftUI + RoomPlan + RealityKit, iPhone only, portrait only.

> **Deployment-target decision (binding).** The client asked for iOS 17+. We ship **iOS 18.0** as the floor. Justification, from research: `PhysicsSimulationComponent` (the *only* way to set gravity), `PhysicsSimulationEvents.WillSimulate` (the only correct per-physics-step hook — `SceneEvents.Update` measured a **2.017× force error** on 120 Hz panels), `SolverIterations`, `GroundingShadowComponent`, `ImageBasedLightComponent`, `.realityViewCameraControls`, and `Vision.ClassifyImageRequest`/`ImageRequestHandler` are **all iOS 18+**. RoomPlan needs LiDAR, so every device that can run Ledge at all (iPhone 12 Pro and later Pro/Pro Max) supports iOS 18. The iOS 17 floor costs us the entire physics engine and buys zero addressable users. `project.yml` must be updated: `deploymentTarget.iOS: "18.0"`, `SWIFT_VERSION: "6.0"`, `SWIFT_STRICT_CONCURRENCY: complete`.

**Contents**

1. [Product — screens, flow, states](#1-product)
2. [Design system — the merged Zip × Lyft language](#2-design-system)
3. [Architecture — modules, data model, persistence, accounts, DI](#3-architecture)
4. [The physics engine — two tracks, one truth](#4-the-physics-engine)
5. [Object understanding pipeline](#5-object-understanding-pipeline)
6. [Risk scoring](#6-risk-scoring)
7. [Testing strategy](#7-testing-strategy)
8. [Build plan — work packages](#8-build-plan)

---

# 1. Product

## 1.0 The promise, in one sentence

> Scan your room in three minutes; watch a real earthquake hit *your* furniture; get a ranked, scientifically-defensible list of what will hurt you and exactly how to fix it.

## 1.1 Design principles for the flow

1. **Zero data entry about physics.** The user is never asked a mass, a friction coefficient, a centre of mass, or a material. Everything is inferred (§5). The only questions we ask are ones a person genuinely knows: *which floor are you on*, *how many floors does the building have*, *what's the floor made of*, *is this a bedroom*.
2. **Progressive disclosure of rigor.** Headline is a band and a plain sentence. One tap gets the number. Two taps get the equation, the inputs, and the citation. Never hide the science; never lead with it.
3. **Never block on the network.** The full report renders from prior-only data. The LLM pass upgrades cards in place (§5.7).
4. **The simulation is a demonstration; the report is the verdict.** They are reconciled by construction (§4.7) so they can never contradict each other, and the UI never presents a physics-engine number as a finding.
5. **One persistent composition per phase.** Following Lyft: the 3D stage is a persistent layer; the *sheet content* swaps and the *sheet resizes*. We do not push/pop between "view room", "configure quake", "watch quake", "read results" — it is one screen with four sheet states.

## 1.2 Screen inventory

Numbering is stable and referenced by the build plan (§8). `S-nn` identifiers appear in view file names.

| ID | Screen | Presentation |
|---|---|---|
| S-01 | Launch / cold-start gate | Full screen, no chrome |
| S-02 | Onboarding carousel (3 pages) | Full screen, paged |
| S-03 | Sign in | Full screen |
| S-04 | Account created / profile | Sheet |
| S-05 | Permission priming — camera & LiDAR | Full-screen modal |
| S-06 | Home / Room library | Root tab 1 |
| S-07 | New scan — building context | Full screen form, 3 steps |
| S-08 | Device-unsupported / demo-room | Full screen |
| S-09 | Scan (live capture + coaching) | Full screen, camera |
| S-10 | Scan review / quality gate | Bottom sheet over frozen 3D |
| S-11 | Processing (object understanding) | Full screen |
| S-12 | Room viewer (3D stage, idle) | Stage + sheet, detent `peek` |
| S-13 | Earthquake configurator | Stage + sheet, detent `medium` |
| S-14 | Simulation running | Stage + transport bar |
| S-15 | Results / report | Stage + sheet, detent `large` |
| S-16 | Object detail + mitigation | Full-height sheet |
| S-17 | Fix-it plan (checklist) | Full screen |
| S-18 | Room detail (saved room header) | Part of S-06 push |
| S-19 | Settings | Root tab 2 |
| S-20 | Method & sources ("How we know") | Push from Settings + from any `?` |
| S-21 | Share / export | System share sheet + a rendered card |

There are **two tabs only**: `Rooms` (S-06) and `Settings` (S-19). Everything else is pushed or presented.

## 1.3 End-to-end flow

```
S-01 Launch
  ├─ first run ──────────► S-02 Onboarding ─► S-03 Sign in ─► S-05 Permissions ─► S-06
  └─ returning ──────────► S-06 Home
S-06 Home
  ├─ "Scan a room" ─────► S-07 Building context ─► S-09 Scan ─► S-10 Review
  │                             └─(no LiDAR)────► S-08 Unsupported ─► loads demo room ─► S-11
  ├─ tap a saved room ──► S-12 Room viewer
  └─ Settings tab ──────► S-19
S-10 Review ──accept──► S-11 Processing ──► S-12 Room viewer
S-12 Room viewer ──"Simulate an earthquake"──► S-13 Configurator
S-13 ──"Shake it"──► S-14 Simulation ──auto on finish──► S-15 Results
S-15 ──tap object──► S-16 Object detail ──"Add to plan"──► S-17 Fix-it plan
S-15 ──"Run again"──► S-13   (state preserved, no re-processing)
```

**Hard rule:** from tapping "Scan a room" to seeing S-15 with a complete report must be **≤ 5 minutes** on a wifi-connected iPhone 15 Pro scanning a 20 m² bedroom, of which ≤ 90 s is app time (the rest is the user walking around).

## 1.4 Screen specifications

### S-01 Launch / cold-start gate

**Purpose.** Decide where to go before the first frame the user perceives.

**Contents.** Full-bleed `ink` (`#1A0826`) field. Centred wordmark "Ledge" in Display/`title1`, `fearless` `#AA8FFF`. A 2 pt seismic trace draws left-to-right across the wordmark's baseline over 700 ms (one loop, no repeat).

**States.**
- *Loading* (default, ≤ 400 ms): the trace animates. Work performed: `RoomStore.loadIndex()`, `AccountService.restore()`, font registration assert.
- *Migration* (rare): if `RoomLibraryIndex.schemaVersion < current`, show "Updating your rooms…" and a 4 pt progress bar. Never longer than 3 s; if it exceeds, fall through to S-06 and migrate lazily per room.
- *Error*: index unreadable → we do **not** show an error here. We rename the corrupt index to `RoomLibraryIndex.corrupt-<ts>.json`, rebuild by scanning `Rooms/` for `.ledgeroom` packages, and continue. A non-blocking toast on S-06 says "Recovered N rooms."

### S-02 Onboarding carousel

**Purpose.** Establish what the app does and earn the camera permission ask. Three pages, swipe or "Next", "Skip" as a tertiary text button top-right.

Layout follows the Zip onboarding pattern verbatim (research §8): top ~35 % is type only on a flat brand field; bottom ~65 % is one hero artifact bleeding off the bottom edge.

| Page | Headline (Display `title1`, 40/46, `fearless` on `ink`) | Sub (`body1`, 17/24, `onInkSecondary`) | Hero |
|---|---|---|---|
| 1 | "Your room.<br>Your earthquake." | "Ledge scans your actual room with the LiDAR scanner and builds a physics-accurate 3D copy of it." | Wireframe room isometric assembling itself, 3 s loop |
| 2 | "Watch what<br>falls." | "We shake it with a real accelerogram — a recorded or synthesised ground motion at the intensity you choose." | Bookcase toppling loop, 2.4 s, ease-out hold |
| 3 | "Then fix it<br>in an hour." | "Every hazard gets a ranked score, the reason, and the FEMA-recommended fix. Most cost under $20." | Anchor-bracket exploded diagram |

**States.** No loading/error. Empty is impossible. Page control is Zip's animated-width dot (8 pt dots, active dot animates width to 24 pt, 250 ms linear, `fearlessDark` at 20 % / 100 %).

**Exit.** Page 3's primary CTA is "Get started" → S-03.

### S-03 Sign in

**Purpose.** Create the account. Sign in with Apple is the **only** method (§3.5).

**Contents.** `ink` field. Title `title2` "Save your rooms." Body: "An account keeps your scans, reports and fix-it plans across devices. We never see your room — it stays on your iPhone and in your private iCloud." Then `SignInWithAppleButton(.signIn, style: .white)` at 56 pt, pill (we override the corner radius to `height/2` to match our button language). Below: a tertiary "Continue without an account" (48 pt, `onInkInteractive`), which creates a local-only anonymous profile.

**States.**
- *Idle*
- *Authenticating*: button label replaced by a 20 pt indeterminate ring; button disabled at 62 % white veil (Lyft's disabled treatment).
- *Error*: inline `label2` in `negative` under the button — "Couldn't sign in. Try again." Never modal. `ASAuthorizationError.canceled` is silent.
- *Success*: 250 ms crossfade to S-05.

### S-04 Account / profile sheet

Presented from S-19. Shows display name (editable, from Apple's `fullName` if granted, else "You"), email relay status, sign-in date, device count, and three rows: *Sync to iCloud* (switch), *Export all rooms*, *Delete account and all data* (destructive). Delete requires a typed confirmation of the word `DELETE` in a `LedgeTextField` — this is irreversible and wipes the local package store and the CloudKit private zone.

### S-05 Permission priming — camera & LiDAR

**Purpose.** Never trigger the system camera prompt cold.

**Contents.** Card-centred layout on `bgSecondary`. 88 pt icon well (`fearlessLightest` circle, LiDAR glyph). `headline2` "Ledge needs the camera." `body2`: "The camera and LiDAR scanner measure the shape of your room and the size of every object in it. Frames are processed on your iPhone. Nothing is recorded or uploaded." Primary CTA 56 pt pill "Allow camera access" → triggers `AVCaptureDevice.requestAccess`. Tertiary "Not now" → S-06 with scanning disabled.

**States.**
- *Undetermined*: as above.
- *Denied* (returning user): copy changes to "Camera access is off." CTA becomes "Open Settings" (`UIApplication.openSettingsURLString`).
- *Restricted*: CTA hidden, body explains parental restriction, tertiary "Use the demo room" → S-08.

### S-06 Home / Room library

**Purpose.** The root. A list of scanned rooms with their worst finding, plus the primary action.

**Contents, top to bottom.**
1. Large title bar — `headline1` (28/37) "Rooms", left, 16 pt gutter; collapses to a 17 pt centred title on scroll (Lyft §6.6).
2. **Hero action card** — full-width, 16 pt gutter, `radius-lg` 16, fill `ink`, 24 pt padding, `elevation-3`. Contains `title3` `fearless` "Scan a room", `subtitle2` `onInkSecondary` "About 3 minutes", and a trailing 44 pt circular `fearlessDark` button with a 20 pt arrow. Full card is one tap target → S-07.
3. **Section header** `headline3` "Your rooms" + trailing `label1Heavy` `interactive` "Edit".
4. **Room rows** — 88 pt rich rows (Lyft §6.3). Leading: 56 × 56 rounded-12 thumbnail — an isometric render of the room's floor plan, generated at save time. Title `title1` room name. Subtitle `subtitle3` `textTertiary` "12 objects · scanned 4 Aug". Trailing: `RiskBadge` (§2.7.6) showing the room's worst band + a 16 pt chevron.
5. Bottom inset 16 pt + safe area.

**States.**
- *Loading*: 3 skeleton rows (`surfaceSecondary` blocks, 1200 ms shimmer). Hero card renders immediately — it never needs data.
- *Empty*: hero card, then a centred empty state (§2.7.11): 120 pt lavender spot illustration of an empty room, `headline3` "No rooms yet", `body2` `textSecondary` "Scan the room you sleep in first. That's where most earthquake injuries happen.", no button (the hero card *is* the button).
- *Error*: only if the whole index is unreadable after recovery. Shows `ErrorStateView` with "Couldn't open your library" and a "Try again" secondary button.
- *Editing*: rows gain a leading 24 pt destructive circle; swipe-to-delete is always available regardless of edit mode. Delete shows a Lyft-style dialog (radius 20, 24 pt padding, stacked buttons, primary on top).

### S-07 New scan — building context

**Purpose.** Collect the *only* four inputs that change the physics and that we cannot infer. Three steps, one question per screen, with a 4 pt progress bar under the nav bar.

| Step | Question | Control | Feeds |
|---|---|---|---|
| 1 | "Which floor is this room on?" + "How many floors does the building have?" | Two `LedgeStepper`s (40 pt circular −/+, value `title1` between). Defaults 1 and 1. | `z/h = (n−1)/N`, §4.5 |
| 2 | "What's the building made of?" | 4 selectable list rows (Zip §7.4 selection pattern): *Wood frame house* (default), *Concrete or masonry*, *Steel frame*, *Not sure* (→ wood frame) | `C_t`, `x` → `T_a`, §4.5 |
| 3 | "What's the floor surface?" | 5 chips: *Carpet*, *Hardwood*, *Tile*, *Vinyl or laminate*, *Concrete* | Default μ pair per object footing, §5.6 |

A fourth, optional step appears only if `RoomCaptureSession.isSupported == false`: "Pick a demo room" → S-08.

Also on step 3, a disclosure row "Advanced" reveals **Soil class** (5 rows, default *Stiff soil (D)* which is the ASCE default) — this is the only place we expose a term a layperson won't know, and it is behind a disclosure with a plain-language subtitle per row from `SoilClass.detail`.

**States.** Each step: *idle* / *selected*. The docked CTA ("Next", then "Start scanning") is **disabled at 62 % white veil** until a selection exists; steps 1 and 3 have defaults so they are never disabled.

**Exit.** Produces a `BuildingContext` and pushes S-09.

### S-08 Device unsupported / demo room

Shown when `RoomCaptureSession.isSupported == false` (no LiDAR, or Simulator). **Not a dead end.**

**Contents.** `headline2` "This iPhone doesn't have a LiDAR scanner." `body2` explaining that scanning needs iPhone 12 Pro or later Pro models. Then a section "Try it on a demo room" with three room cards (Bedroom, Living room, Studio apartment) backed by bundled `CapturedRoom` JSON fixtures (§7.4). Selecting one runs the entire downstream pipeline for real — object understanding, physics, risk — on the fixture. Everything except capture is genuine.

### S-09 Scan (live capture)

**Purpose.** Get a high-quality `CapturedRoom`. Uses `RoomCaptureView` for Apple's coaching overlay (research: it is the only way to get the animated wall/object visualiser and the VoiceOver guidance for free), with our own HUD on top.

**Contents.**
- Layer 0: `RoomCaptureView` (via `UIViewRepresentable`), full bleed, backed by **our own** `ARSession` (iOS 17+ initialiser) so `ScanFramePump` can poll `currentFrame` without contending for the delegate slot.
- Layer 1 (top): a 32 pt pill over the camera, `surface` fill at 92 %, `elevation-4`, containing the live instruction text (`label2Heavy` 13/500) mapped from `RoomCaptureSession.Instruction`:

| Instruction | Copy | Icon |
|---|---|---|
| `.normal` | "Looking good — keep going" | check |
| `.moveCloseToWall` | "Move closer to the wall" | arrow.forward |
| `.moveAwayFromWall` | "Step back a little" | arrow.backward |
| `.slowDown` | "Slow down" | tortoise |
| `.turnOnLight` | "Turn on a light" | lightbulb |
| `.lowTexture` | "Point at something with more detail" | scribble |
| `@unknown default` | "Keep scanning" | — |

- Layer 1 (top-left): 48 pt circular close button (Lyft map-control treatment: `surface` fill, `elevation-4`, 24 pt glyph), 16 pt from safe area.
- Layer 2 (bottom): a **coverage bar** — not a spinner. Four 4 pt segments labelled `Walls · Floor · Doors · Objects`, each filling as `completedEdges.count == 4` fractions and object counts rise. Below it, a live count "7 objects found" in `subtitle3`.
- Layer 3 (bottom): docked 56 pt pill CTA "Done scanning", `fearlessDark`, 16 pt gutters, 16 pt + safe area. Disabled (62 % veil) until at least 3 walls and 1 floor exist.
- A 44 pt "torch" toggle sits above the CTA on the trailing edge when ambient lux is low (we read `ARFrame.lightEstimate.ambientIntensity < 120`).

**States.**
- *Preparing* (ARSession warming): the whole HUD is hidden, a centred `body2` "Point at a wall to begin."
- *Scanning*: as above.
- *Thermal warning* (`ProcessInfo.thermalState >= .serious`): a `warning` toast — "Your iPhone is warm. Finish soon for the best accuracy."
- *Error*: `CaptureError` cases each map to a full-screen takeover with a specific message and a "Try again" / "Use a demo room" pair. `.exceedSceneSizeLimit` → "This space is too large. Scan one room at a time." `.worldTrackingFailure` → "Lost track of the room. Start again from a corner." `.deviceTooHot` → "Your iPhone needs to cool down." `.deviceNotSupported` → routes to S-08. `@unknown default` → generic.
- *Elapsed guard*: at 4:30 a non-blocking banner "Scans over 5 minutes lose accuracy — wrap up when you can."

**Behaviour.** `RoomCaptureViewDelegate.captureView(shouldPresent:error:)` returns `true` (let RoomPlan run `RoomBuilder` with `.beautifyObjects` and present its result). `captureView(didPresent:error:)` hands the `CapturedRoom` to S-10. In parallel we persist the `CapturedRoomData` blob for future re-processing. `stop(pauseARSession: false)` is used so a follow-up scan could join the same world origin (we don't ship multi-room in v1 but must not destroy the option).

`ScanFramePump` runs at **1.0 fps** throughout, deep-copying pixel buffers and retaining, per object identifier, the single best crop (largest projected box area weighted by centrality) — see §5.3.

### S-10 Scan review / quality gate

**Purpose.** Refuse to build a report on a bad scan.

**Contents.** The frozen 3D room (RealityKit, orbitable) fills the screen; a `medium`-detent sheet contains: `headline2` "How did it go?", then a **quality checklist** of 4 rows, each with a 24 pt status glyph:

| Check | Pass rule | Fail copy |
|---|---|---|
| Room shape | ≥ 3 walls, ≥ 1 floor, floor polygon area 4–120 m² | "We couldn't close the room outline." |
| Wall completeness | ≥ 80 % of walls have `completedEdges.count == 4` | "Some walls weren't fully scanned." |
| Confidence | ≥ 70 % of surfaces + objects at `.high`, none `.low` above 30 % | "Parts of the scan are low confidence." |
| Objects | ≥ 1 object detected | "No furniture was detected." |

Below, a horizontal strip of detected-object chips (36 pt pills, `surfaceSecondary`, icon + count: "3 storage", "1 bed", …).

**States.**
- *All pass*: primary "Build my report", tertiary "Scan again".
- *Any fail*: an `warning` inline card at the top of the sheet naming the failures. Primary becomes "Scan again" (`fearlessDark`); "Continue anyway" is demoted to a tertiary text button and, if used, sets `ScanQuality.degraded = true`, which puts a persistent caveat banner on S-15.
- *Editing*: rows in the object strip are long-pressable → a menu to delete a spurious object or re-label it (writes an `ObjectOverride`).

### S-11 Processing

**Purpose.** Cover the 6–20 s of object understanding and physics precomputation with something honest and calm. This is where we earn trust.

**Contents.** Full screen, `bgPrimary`. A 200 pt square isometric room render at the top that fills in progressively (walls → floor → object silhouettes → object *labels*). Below, a **stepper list** (Zip §7.6: 32 pt numbered circles, `fearlessLightest` fill) with four steps, each with a `title2` label and a `subtitle3` detail line that updates live:

1. **Reading the room** — "9 objects, 4 walls, 1 door"
2. **Identifying objects** — "Bookcase, dresser, bed, TV…" (fills as the on-device Vision pass completes each)
3. **Estimating weight and balance** — "About 86 kg (66–106 kg)" for the object currently being merged
4. **Running the earthquake** — "Ensemble 14 of 24"

The active step's circle is `fearlessDark` with a white numeral; completed steps get a check; pending steps are `gray300`.

**States.**
- *Running*: as above. Steps 1–3 can complete out of order; the UI shows them in order but marks each independently.
- *AI unavailable* (opt-out, offline, 401, or all requests failed): step 2's detail line reads "Using on-device identification" and a small `label2` `textTertiary` note appears — "Smarter details are off." **No error, no blocking.** This is the degradation ladder of research §8.2 made visible.
- *Slow*: after 20 s, a tertiary "Skip AI details" button appears; tapping it cancels in-flight LLM tasks and finalises with priors.
- *Error*: only a hard failure (no objects at all, or physics engine throw) reaches an error state → `ErrorStateView` "We couldn't build a report from this scan" + "Scan again".

**Exit.** Auto-advances to S-12 on completion with a 300 ms `enter` crossfade + 8 pt rise.

### S-12 Room viewer (3D stage, idle)

**Purpose.** The persistent stage. This screen, S-13, S-14 and S-15 are **one screen** with different sheet content and detent (Lyft §7.1).

**Contents.**
- **Stage** (z0): `RealityView`, non-AR, orbit camera (`.realityViewCameraControls(.orbit)`). Room rendered from the parametric `CapturedRoom` — walls as 8 cm extruded planes (RoomPlan gives zero thickness; we extrude for render only), floor from `polygonCorners`, objects as PBR boxes with per-archetype materials. One `DirectionalLightComponent` + shadow, one `ImageBasedLightComponent`, `GroundingShadowComponent` on floor-standing objects only.
- **Floating controls** (z1): top-left 48 pt circular back; top-right 48 pt circular overflow (Rename, Re-scan, Export USDZ, Delete). Bottom-right, above the sheet: a 48 pt "recentre camera" control. All translate with the sheet (Lyft §6.5).
- **Sheet** (z3) at `peek` detent (~180 pt): grabber; `headline3` room name; `subtitle3` "12 objects · Ground floor of 2 · Hardwood"; docked 56 pt pill CTA **"Simulate an earthquake"**.

**States.**
- *Loading*: stage shows a wireframe of the room while meshes build; sheet content is skeletonised.
- *Loaded*: as above.
- *Object selected* (tap an object in 3D): the object gets a 2 pt `ink` outline (Lyft's "select with ink, not colour"), the sheet expands to `medium` and shows the object summary card with an "Open details" row → S-16.
- *Error*: mesh generation failure falls back to a flat floor-plan 2D view with a `warning` banner. The report is unaffected.
- *Already-simulated room*: the CTA reads "See the report" (→ S-15) and a secondary 48 pt pill "Run it again" (→ S-13) sits above it.

### S-13 Earthquake configurator

Sheet at `medium` detent (~58 %) over the stage. **This is the app's signature screen.** It borrows Zip's selectable-row pattern wholesale.

**Contents.**
1. Grabber, then `headline2` "How big?" with a trailing tertiary "?" → S-20.
2. **Segmented selector** (40 pt track, pill-in-pill, Lyft §6.7): `By intensity` | `By magnitude`.
3. **Intensity mode** — a vertical list of 6 selectable rows for MMI V–X, using the Zip selection pattern exactly: unselected row is 64 pt, white, no border, label `title1` in `textSecondary`; **selected row grows to 78 pt, gains a 1 pt `fearless` border, a `fearlessLightest` fill, radius 16, and overhangs the card by 8 pt each side while its label scales to `title3`**. Each row shows:
   - Leading: a **segmented intensity ring** (Zip §7.6) — 48 pt, 2 pt stroke, 10 arcs with 10° gaps, filled `fearlessMid` up to the MMI level, `fearlessLightest` beyond, Roman numeral centred.
   - Title: `Strong` / `Very strong` / `Severe` / `Violent` / `Extreme` (from `MercalliIntensity.shakingLabel`).
   - Subtitle: `subtitle3` "0.13 g · furniture slides, books fall" (from `representativePGAInG` and `contentsDescription`).
4. **Magnitude mode** — two controls: a magnitude slider 5.0–8.5 (step 0.1, value shown in `display2` 36/45 above it, rolling digits) and a distance slider 2–100 km (log scale). Below them, a live `label1` readout: "≈ 0.29 g at your building · intensity VII". Computed with Joyner–Boore 1981 + the site factor, then Worden 2012 forward.
5. **Advanced disclosure** (collapsed by default): `Ground motion` — `Synthetic (recommended)` | `El Centro 1940` | `Northridge 1994 Sylmar` | `Kobe 1995 JMA`; and `Random seed` with a "shuffle" affordance. Changing the seed re-rolls the accelerogram and is the honest way to show the non-monotonicity of overturning (research §4.5.4).
6. A **floor-amplification strip**: a small 56 pt-tall diagram of the building with the user's storey highlighted and the caption "Your floor shakes about **1.9×** as hard as the ground" — this is `H_f` and it is one of the most persuasive things in the app.
7. Docked CTA: 56 pt pill, `fearlessDark`, **"Shake it"**.

**States.** *Idle* / *selection changed* (all derived readouts animate with 250 ms linear colour + `change` curve for numbers) / *computing preview* (the readout shows a 3-dot shimmer for the ≤ 80 ms it takes to regenerate). No error state — every input is bounded.

### S-14 Simulation running

**Purpose.** The show.

**Contents.**
- The stage fills the screen; the sheet retracts to a **transport bar** (a 96 pt-tall floating bar, 16 pt gutters, 16 pt above safe area, `surface` fill, radius 24, `elevation-5`).
- Transport bar contents: a scrub track (4 pt, radius 2, track `gray300`, fill `ink`) with a playhead; below it a row: elapsed/total (`value2` monospaced digits), a 44 pt play/pause, a speed control (`0.25× · 0.5× · 1×` chips), and a "Replay" 36 pt pill.
- **Live PGA meter**: a 4 pt vertical bar on the trailing screen edge, 200 pt tall, filling from the bottom in the band colour, with a tick at the peak reached. Label at top `label2Heavy` "0.31 g".
- **Impact ticker**: as objects fail, a stack of at most 3 toasts rises from the bottom-left, each `radius-12`, `surfaceInverse` fill, 15/400 white: "Bookcase toppled — 2.4 s". Each lives 2.5 s.
- Camera: an automatic director. Frames the whole room for the first 2 s, then cuts to a 2.5 s medium shot of the first object to fail, then holds a wide. Manual drag at any point takes over permanently (a 36 pt "Auto camera" pill re-enables it).

**States.**
- *Countdown*: 3-2-1 in `display1` (48/49), centred, `fearless`, 250 ms per step, with a haptic tick.
- *Running*: as above. Haptics: a `UIImpactFeedbackGenerator(.rigid)` fired on each rocking impact event, intensity scaled by `impactSpeed`, rate-limited to 12 Hz. Continuous shake is conveyed by a `.soft` generator at 30 Hz modulated by |a(t)| — this is the single highest-delight detail in the app.
- *Paused*
- *Finished*: motion stops, a 500 ms settle, then auto-transition to S-15 (sheet rises to `large` with the `enter` curve, 350 ms).
- *Reduce Motion enabled*: the shake amplitude of the **camera** is zeroed (objects still move — that's the content, not decoration), haptics reduced to one per failure, and the auto-director is disabled.
- *Thermal / low-power*: if `ProcessInfo.isLowPowerModeEnabled` or thermal ≥ `.serious`, we drop to a reduced-fidelity stage (no shadows, 30 fps cap) and show a `label2` note. **The verdict is unaffected** — it comes from the analytic engine (§4).

### S-15 Results / report

Sheet at `large` detent (~92 %) over the settled stage.

**Contents, top to bottom.**
1. Grabber. Header block: `headline1` (28/37) "Bedroom", trailing `label1Heavy` `interactive` "Share".
2. **Verdict card** — full-width, radius 16, 24 pt padding, fill = band surface tint, no shadow. Contains:
   - `display2` (36/45) the count: "3 hazards"
   - `body1` "at intensity VIII — severe shaking"
   - a 4-segment stacked bar showing the band distribution across all objects
   - a `label2` footnote "Based on 24 simulated ground motions."
3. **Ranked hazard list.** Rows sorted by score descending. Each is an 88 pt rich row:
   - Leading: 56 pt rounded-12 thumbnail — a rendered still of the object *in its failed state*.
   - Title `title1` "Tall bookcase".
   - Subtitle `subtitle3` `textTertiary` "Topples onto the bed · 1360 J".
   - Trailing: `RiskBadge` (score + band) + chevron.
   - Row press → S-16.
4. **"Everything else"** collapsed section (a 48 pt tertiary "Show 9 safe objects" row) listing Low-band objects with a green check.
5. **Method footer**: `label2` `textTertiary` "Scores follow FEMA E-74 with Housner rocking dynamics. Tap to see the maths." → S-20.
6. Docked CTA: 56 pt pill "Make a fix-it plan" → S-17.

**States.**
- *Loading*: verdict card and 3 rows skeletonised.
- *Empty (no hazards)*: the verdict card turns `positive`-tinted, `display2` "Nothing falls", `body1` "At intensity VIII, everything in this room stays put. That's unusual — nice work." Followed by the full object list anyway (people want to see it), and the CTA becomes "Try a bigger earthquake" → S-13.
- *Degraded scan*: a persistent `warning` inline card above the verdict: "Part of this scan was low confidence, so these results are less certain."
- *Prior-only*: a `label2` chip on affected rows reading "Estimated" instead of "AI-refined" (§5.7).
- *Error*: not reachable — if the analytic engine throws, we never leave S-11.

### S-16 Object detail + mitigation

Full-height sheet (92 %), scrollable, with the object isolated and spotlit on the stage behind it.

**Contents.**
1. **Hero**: 200 pt tall, the object's before/after pair as a 2-up with a 1 pt divider — "Now" and "After the quake".
2. **Verdict strip**: `RiskBadge` large variant + `headline3` "Severe — 90/100" + a plain sentence: "This bookcase will topple onto the bed."
3. **Why** — 4 rows, `LedgeStatRow` (label left `label1` `textTertiary`, value right `value1Heavy`):
   - "Weight" · "about 86 kg (66–106 kg)" + an "AI-refined" chip
   - "Height ÷ depth" · "6.3 — very tall and narrow"
   - "Tips at" · "0.15 g · your floor reaches 0.55 g"
   - "Needs to be hit at" · "0.28 m/s · the quake delivers 0.45 m/s"
   Each row is tappable → a `LedgeDisclosure` that reveals the formula, the inputs, and the citation (e.g. `a_rock = g·b/h_cm`, Housner 1963).
4. **What happens** — a 3-step timeline (vertical stepper): "0.0 s — shaking starts", "2.4 s — starts rocking", "3.1 s — topples, 1.36 kJ of impact energy". Times come from the analytic solver's `timeOfFailure`.
5. **Consequence breakdown** — the 7 weighted factors (§6.3) as a horizontal stacked bar plus a legend, with each factor's contribution in points. This is the "publish the rubric" requirement.
6. **How to fix it** — the mitigation block. `headline3` "Fix it", then 1–3 `MitigationStep` cards, each with: a title (`title1`), the FEMA E-74 section reference (`label2` `textTertiary`), a difficulty chip (*10 min · $12 · basic tools*), an exploded 120 pt diagram, and a body describing the exact hardware ("Two steel L-brackets, ¼″ × 2½″ lag screws into studs at 400 mm centres"). Below the steps: **"After this fix: Low (8/100)"** — we re-run the analytic engine with the mitigation applied (`isRestrained = true`, or μ raised, or CoM lowered) and show the actual new score. This closes the loop and is the app's strongest retention hook.
7. Docked CTA: "Add to my fix-it plan" (or "Added ✓" as a `positive`-tinted secondary once added).

**States.** *Loading* (skeleton) / *loaded* / *mitigated* (user marked it done: hero gets a `positive` overlay, score shown struck-through with the new score beside it) / *not applicable* (built-in fixtures: the fix block is replaced by "Built in — nothing to do").

### S-17 Fix-it plan

Full screen, pushed. A checklist of every mitigation the user added, grouped by room, each a 72 pt row with a 24 pt checkbox (radius 6, Lyft spec), title, and a trailing "$12 · 10 min". A header card totals the plan: "6 fixes · about $74 · 2 hours" and a `positive` progress ring showing completion. A trailing section "Shopping list" aggregates hardware across fixes into a copyable list. Ticking every item in a room triggers a full-screen `positive` celebration (Yuzu confetti, 900 ms, once) and re-scores the room.

**States.** *Empty* ("Nothing in your plan yet" + "Browse hazards"), *in progress*, *complete*.

### S-19 Settings

Grouped list, Lyft row spec, section headers `headline3`.

- **Account**: profile row → S-04; "Sync with iCloud" switch.
- **Smarter object details**: a switch, with a `subtitle3` explaining exactly what leaves the device, verbatim from research §8.1. Below it, `label2` "Last used: 4 Aug · 12 objects refined".
- **Simulation**: `Default intensity` (picker), `Ground motion` (picker), `Simulation quality` (Auto / Performance / Fidelity), `Haptics` switch, `Reduce camera shake` switch.
- **Units**: Metric / Imperial (affects masses, lengths, energies; g and MMI are unit-invariant).
- **About**: "How Ledge works" → S-20; "Sources and citations" → a scrollable bibliography rendered from `Sources.json`; "Privacy"; "Licences" (font OFL, ESM CC-BY attributions); version + build.
- **Danger zone**: "Delete all rooms" (destructive).

### S-20 Method & sources

A long-form, beautifully typeset explainer. Sections: *Where the shaking comes from* (GMICE/GMPE, with the MMI table), *How your floor amplifies it* (with the H_f diagram), *How we weigh your furniture* (the prior + LLM merge, with the clamp explained), *How we decide if something falls* (Housner + Newmark, with an interactive slider showing the rocking threshold vs aspect ratio), *How we score risk* (the rubric with weights), and *What we're not sure about* (the honest uncertainty section — μ ±25 %, mass ±30 %, the non-monotonic overturning boundary). Every claim carries a superscript footnote marker (Zip §8 — superscript footnote culture) linking to the bibliography.

### S-21 Share / export

Renders a 1080 × 1920 shareable card: the room's isometric render, the verdict, the top three hazards, and a Ledge wordmark. Also offers "Export room (.usdz)", "Export report (PDF)", and "Export data (JSON)".

## 1.5 Global states and behaviours

| Concern | Rule |
|---|---|
| Offline | Everything except the LLM refinement works. A single `label2` note where relevant. No modal ever. |
| Dark mode | **Not shipped in v1.** `UIUserInterfaceStyle: Light` is already pinned in `project.yml`. The design system carries dark tokens (§2.2) so v1.1 is a token swap, not a redesign. The 3D stage is always dark regardless. |
| Dynamic Type | Supported to `.accessibility3`. Display roles cap at `.xxxLarge`; text roles scale fully. All rows grow vertically; no truncation of a hazard name is permitted. |
| VoiceOver | Every risk badge announces "Severe, ninety out of one hundred". The 3D stage exposes an accessibility element per object with its name and verdict. The simulation exposes a live region announcing failures. |
| Reduce Motion | Sheet translations → 200 ms opacity crossfades; camera shake off; confetti off; the object physics still animate (content, not decoration). |
| Haptics | Opt-out in Settings. Off by default when Low Power Mode is on. |
| Errors | Never a `UIAlertController` except for destructive confirmations. Inline `ErrorStateView` or a toast. |
| Analytics | Local-only counters (`TelemetryStore`) surfaced in Settings; nothing transmitted in v1. |

---

# 2. Design system

**Name:** LDS (Ledge Design System). Namespace in code: `Ledge.*` token enums, `L`-prefixed components (`LButton`, `LCard`, …).

## 2.0 The thesis

The merge is not a blend — it is an **allocation**. Each system wins where it is strongest:

| Concern | Winner | Why |
|---|---|---|
| **Structure** — layout, sheets, detents, list rows, top bars, the persistent-stage composition | **Lyft** | Lyft's whole app is one map + one resizing sheet. Ledge's whole app is one 3D stage + one resizing sheet. It is the same problem. (Lyft §7.1) |
| **Shape language** — pill buttons, pill chips, circular map controls, 12–24 pt cards | **Lyft** | Lyft §4: "primary and secondary buttons are full pills" is *the single most identifying rule*. Zip's own research corrects the brief and says Zip buttons are 8 pt — so pills come from Lyft. |
| **Type discipline** — few sizes, few weights, hierarchy from weight not size, zero tracking on display | **Lyft** | Lyft §2.3: three working sizes (17/15/13), four weights, title vs subtitle differ only by weight. This is what keeps a dense hazard list calm. |
| **Motion** | **Lyft** | Lyft ships real duration + curve tokens with a designed asymmetry (exits shorter than enters). Zip's are Material defaults. Exception below. |
| **Colour** — the ink, the neutrals, the brand purple, the accent | **Zip** | Zip §2.2: `#1A0826` is `hsl(281, 65%, 9%)` — a near-black that is secretly deep purple. Zip's "tint every neutral toward purple" is called out as *the highest-leverage item*. Lyft's ink `#1D0C17` is plum-tinted the same way but less saturated; Zip's is bolder, and Ledge needs bold. |
| **Type scale (the numbers)** | **Zip** | Zip §3.3 ships an explicit `--native-*` ramp mirroring their own mobile app, including the counter-intuitive **positive tracking on small text, zero on display**. We take Zip's sizes/tracking and Lyft's weight/role discipline. |
| **Selection expressed as size + containment** | **Zip** | Zip §7.4: the selected row grows, overhangs its card, and scales its type 33 %. This is the single most distinctive interaction in either app and it is exactly right for the intensity picker (S-13). |
| **Colour-only transitions** | **Zip** | Zip §9: colour transitions are `linear`, deliberately not eased. 41 occurrences. Copy it. |
| **Shadows** | Merged | Lyft's *geometry* (two-layer: 1 px ambient + directional key; omnidirectional `panel` for sheets) with Zip's *colour* (the brand aubergine at low alpha, never black). |

Two direct conflicts, resolved:

1. **Button radius.** Zip = 8 pt; Lyft = full pill. → **Full pill.** Lyft's is the identifying rule, and the brief explicitly asks for pill shapes.
2. **Screen gutter.** Lyft = 16 pt; Zip = 24 pt. → **16 pt for content screens, 24 pt for hero/onboarding screens.** This is not a compromise; it is literally what both systems do (Lyft §3: "16pt left/right, 24pt on marketing/onboarding"; Zip §4: 24 pt "curtains").

## 2.1 Typography

### 2.1.1 The shipped faces

Already vendored at `Ledge/Resources/Fonts/` and registered in `project.yml` `UIAppFonts`.

| Role | Family | Weights shipped | Licence | Source |
|---|---|---|---|---|
| **Text** (everything ≤ 20 pt, all body/label/row copy) | **Inter** | Regular 400, Medium 500, SemiBold 600, Bold 700 | SIL OFL 1.1 | https://github.com/rsms/inter/releases (static TTFs, `Inter-Regular.ttf` etc.) |
| **Display** (≥ 24 pt headlines, hero numerals, the wordmark) | **Instrument Sans** | Medium 500, SemiBold 600, Bold 700 | SIL OFL 1.1 | https://github.com/Instrument/instrument-sans (static TTFs) |

**Justification.** Lyft §2.2 names exactly this pairing as the pragmatic iOS substitution for Rebel Sans: *"SF Pro for Text roles + Instrument Sans bundled for Display roles"*, and *"Inter (variable, OFL) — closest x-height (0.546 em) and a near-identical humanist-grotesque skeleton"*. We take Inter rather than SF Pro for Text because Ledge must render identically in snapshot tests across simulator OS versions, and because bundling both halves means the brand survives an OS font change. Instrument Sans reproduces Rebel Sans Display's key property — a **narrow, flat-sided grotesque with tight vertical metrics** (Lyft §2.1: Display `H` advance 0.667 em vs Text 0.788 em), which gives us Lyft's signature *wide body under narrow punchy headline* contrast. That contrast is structurally the same idea as Zip's Sharp Grotesk 20-vs-25 width contrast (Zip §3.1, §11 item 7) — one system reads it as "display is wider", the other as "display is narrower"; both are *width contrast*, and we ship the Lyft direction because our headlines are short and numeric ("3 hazards", "0.31 g", "90") where narrow reads as confident, and our body is dense tabular data where wide reads as legible.

Corrections applied per the research:
- Instrument Sans at ≥ 28 pt gets `tracking: -0.015em` (Lyft §2.2).
- Inter at body sizes gets `tracking: +0.008em`, and we additionally apply **Zip's positive tracking on small text** (§2.1.3) which subsumes it.
- Inter is set at **0.97 ×** a cap-matched spec (Lyft §2.2: Inter's caps are taller at 0.727 vs 0.700) — this is already folded into the sizes below; do not apply it twice.
- Ligatures **off** in product (`.fontFeature(.disabledLigatures)`) — Lyft §2.1.
- Numerals in any table, price, mass, energy, time or measurement are **tabular** (`.monospacedDigit()`), per Zip §3.2.

### 2.1.2 The ramp (final, binding)

Sizes and line heights are Zip's verified `--native-*` ramp (Zip §3.3); role names, weights and the weight-not-size hierarchy rule are Lyft's (Lyft §2.3). All values in points. Line height is set via `.lineSpacing(lh - size)` on `Text` or a `LTypeStyle` view modifier that also applies tracking.

| Token | Family | Size | Line height | Weight | Tracking | Use |
|---|---|---|---|---|---|---|
| `display1` | Display | **48** | 52 | 700 | −0.72 (−0.015em) | Hero numerals only: the countdown, the score on a share card |
| `display2` | Display | **36** | 44 | 700 | −0.54 | The verdict count ("3 hazards"), live magnitude readout |
| `title1` | Display | **40** | 46 | 600 | 0 | Onboarding headlines (Zip `--native-title-1`) |
| `title2` | Display | **32** | 40 | 600 | 0 | Full-screen titles (Zip `--native-title-2`) |
| `title3` | Display | **28** | 36 | 600 | −0.42 | Sheet titles, selected-row label (Zip `--native-title-3`) |
| `headline1` | Display | **26** | 32 | 600 | +0.2 | Large nav title, screen headers (Zip `--native-title-4`) |
| `headline2` | Text | **20** | 28 | 600 | +0.3 | Section headers, card titles (Zip `--native-heading-1`) |
| `headline3` | Text | **18** | 24 | 600 | +0.5 | Sub-section headers (Zip `--native-heading-2`) |
| `rowTitle` | Text | **17** | 24 | 500 | 0 | Primary list-row title (Lyft `title-w1`) |
| `rowTitleSm` | Text | **15** | 21 | 500 | +0.4 | Compact row title, **button label** (Lyft `title-w2`) |
| `rowTitleXs` | Text | **13** | 18 | 500 | +0.4 | Dense row title, tab label, chip label (Lyft `title-w3`) |
| `body1` | Text | **17** | 24 | 400 | 0 | Paragraph copy (Lyft `body-w1`) |
| `body2` | Text | **15** | 22 | 400 | +0.4 | Secondary paragraph, row subtitle (Zip `--native-body-2`) |
| `body3` | Text | **13** | 18 | 400 | +0.4 | Metadata, "3 min away"-class lines (Lyft `subtitle-w3`) |
| `label1` | Text | **15** | 21 | 400 | +0.5 | Form label, stat-row label |
| `label1Heavy` | Text | **15** | 21 | 500 | +0.5 | Emphasised label, trailing sheet action |
| `label2` | Text | **13** | 18 | 400 | +0.4 | Small label, footnote |
| `label2Heavy` | Text | **13** | 18 | 500 | +0.4 | Badge label, status pill, chip |
| `value1` | Text | **15** | 21 | 400 | 0 | Right-aligned value — **tabular** |
| `value1Heavy` | Text | **15** | 21 | 500 | 0 | Right-aligned emphasised value — **tabular** |
| `caption` | Text | **11** | 16 | 500 | +0.4 | Superscript footnotes, axis labels (Zip `--native-body-3/4`) |

**Rules (binding).**
1. **Only four weights exist**: 400, 500, 600, 700. There is no 300. 700 appears only in `display1`/`display2` and the wordmark. (Lyft §2.3 rule 1.)
2. **`rowTitle` and `body1` are the same size and differ only by weight.** Same for `rowTitleSm`/`body2` and `rowTitleXs`/`body3`. This is how list rows get hierarchy without size noise. (Lyft §2.3 rule 3.)
3. **Tracking is positive on small text and zero-or-negative on display.** This is Zip §3.3's explicit inversion of the usual instinct, and it is why the ramp survives at 13 pt on a dense hazard list.
4. **Display roles never appear below 26 pt**; Text roles never appear above 20 pt. One exception: `title1`/`title2` are Display and are used only on onboarding and empty states.

```swift
// Ledge/DesignSystem/Tokens/Typography.swift
public enum LFont {
    public enum Family: String {
        case text    = "Inter"
        case display = "InstrumentSans"
        func name(_ w: Weight) -> String { "\(rawValue)-\(w.suffix)" }
    }
    public enum Weight { case regular, medium, semibold, bold
        var suffix: String { switch self {
            case .regular: "Regular"; case .medium: "Medium"
            case .semibold: "SemiBold"; case .bold: "Bold" } }
        var ui: Font.Weight { switch self {
            case .regular: .regular; case .medium: .medium
            case .semibold: .semibold; case .bold: .bold } }
    }
    public struct Style: Sendable, Equatable {
        public let family: Family, size: CGFloat, lineHeight: CGFloat
        public let weight: Weight, tracking: CGFloat
        public let relativeTo: Font.TextStyle       // Dynamic Type anchor
        public let maxScale: CGFloat                // cap for display roles
    }
    public static let display1  = Style(.display, 48, 52, .bold,     -0.72, .largeTitle, 1.35)
    public static let display2  = Style(.display, 36, 44, .bold,     -0.54, .largeTitle, 1.40)
    public static let title1    = Style(.display, 40, 46, .semibold,  0,    .largeTitle, 1.35)
    public static let title2    = Style(.display, 32, 40, .semibold,  0,    .title,      1.40)
    public static let title3    = Style(.display, 28, 36, .semibold, -0.42, .title2,     1.45)
    public static let headline1 = Style(.display, 26, 32, .semibold,  0.2,  .title2,     1.50)
    public static let headline2 = Style(.text,    20, 28, .semibold,  0.3,  .title3,     2.00)
    public static let headline3 = Style(.text,    18, 24, .semibold,  0.5,  .headline,   2.00)
    public static let rowTitle  = Style(.text,    17, 24, .medium,    0,    .body,       2.20)
    // …one static per row of the table above
}

// Applied as:  Text("3 hazards").lStyle(.display2)
public extension View { func lStyle(_ s: LFont.Style, color: Color? = nil) -> some View { … } }
```

## 2.2 Colour

### 2.2.1 Foundation — the ink and the neutrals

Zip §11 item 1: *"Tint every neutral toward purple. Never `#333`, `#666`, `#999`. Highest leverage item on this list."* We obey it literally. Every grey below is Zip's, verbatim from Zip's production CSS custom properties.

| Token | Light | Dark (v1.1) | Source |
|---|---|---|---|
| `ink` | **`#1A0826`** | `#EFEDEE` | Zip `--brand-confidence-base`. `hsl(281, 65%, 9%)` |
| `inkElevated` | `#320E4B` | `#2C2528` | Zip `--brand-confidence-light` |
| `inkBorder` | `#502171` | `#4C4347` | Zip `--brand-confidence-lighter` |
| `bgPrimary` | **`#FFFFFA`** | `#100F0F` | Zip `--background` — warm off-white, **not** `#FFFFFF` (Zip §11 item 3) |
| `bgSecondary` | `#F1F0EC` | `#1E181B` | Lyft `background-secondary` — the warm paper Lyft §1.2 |
| `surface` | `#FFFFFF` | `#151317` | Cards on `bgPrimary` |
| `surfaceElevated` | `#F6F6EE` | `#1E181B` | Zip `--surface-elevation` |
| `surfaceSecondary` | `#1A0826` @ 6 % | `#EFEDEE` @ 12 % | Lyft's *alpha over ink* idea (Lyft §1.6) with Zip's ink. Chips, tinted cards |
| `surfaceTertiary` | `#1A0826` @ 12 % | `#EFEDEE` @ 20 % | Pressed states, track fills |
| `gray300` | `#ECEBE9` | — | Zip `--gray300` |
| `gray500` | `#C6C3C5` | — | Zip `--gray500` — field borders |
| `gray600` | `#8C858E` | — | Zip `--gray600` — placeholder |
| `gray700` | `#786E7A` | — | Zip `--gray700` — muted |
| `gray800` | `#544A5A` | — | Zip `--gray800` |
| `gray900` | `#35293D` | — | Zip `--gray900` |

**Text tiers.** Following Lyft §1.6 (*"secondary/tertiary text are alpha over the primary ink, not separate greys… it's why Lyft text sits so cleanly on tinted cards"*) applied to Zip's ink:

| Token | Value |
|---|---|
| `textPrimary` | `#1A0826` |
| `textSecondary` | `#1A0826` @ 70 % |
| `textTertiary` | `#1A0826` @ 58 % |
| `textPlaceholder` | `#8C858E` |
| `textInverse` | `#FFFFFA` |
| `onInkPrimary` | `#FFFFFA` |
| `onInkSecondary` | `#FFFFFA` @ 82 % |
| `onInkInteractive` | `#C9B3FF` |

### 2.2.2 Brand — the two purples

Zip §11 item 2: *"Use two different purples for two different jobs. `#AA8FFF` for display type on dark; `#6542BE` for anything tappable on light. Never mix."* This is non-negotiable and is enforced by lint (§2.9).

| Token | Hex | Contrast | Role |
|---|---|---|---|
| `fearless` | **`#AA8FFF`** | 8.0:1 on `ink` ✅ / 2.2:1 on white ❌ | **Display type on dark only.** Wordmark, onboarding headlines, selected-row borders, the 3D stage accent. **Never** as text on light. |
| `fearlessDark` | **`#6542BE`** | 7.5:1 on white ✅ | **The interactive colour.** Primary button fill, links, focus, selected controls, active segments. |
| `fearlessDarkest` | `#411361` | — | Label on lavender fills; primary button fill *on dark surfaces* |
| `fearlessMid` | `#C9B3FF` | — | Active/pressed secondary fill, ring fills |
| `fearlessLight` | `#DBCCFF` | — | Hover/secondary fill |
| `fearlessLightest` | **`#EDE6FF`** | — | The workhorse lavender card/surface fill |

### 2.2.3 Accent — Yuzu

| Token | Hex | Role |
|---|---|---|
| `yuzu` | **`#E6FE72`** | The "you fixed it" colour. Completion celebration, `mitigated` badges, the fix-it progress ring fill, the seismic trace accent on `ink`. Zip §2.3: used at **2–5 % of any screen area**. Enforced: Yuzu may only appear on `ink` or `inkElevated` grounds, and only in the mitigation/success semantic. |
| `yuzuDeep` | `#D1E231` | Yuzu on light backgrounds, where `#E6FE72` fails contrast |

### 2.2.4 Semantic — risk bands

This is Ledge-specific and the most load-bearing colour decision in the app: four bands that must be distinguishable, colour-blind-safe, and never confusable with `fearlessDark`. Values are Lyft's ramps (Lyft §1.5), which are already tuned warm to sit next to a plum ink.

| Band | Score | Ink (text/glyph on light) | Surface (tint) | On-ink variant | Contrast |
|---|---|---|---|---|---|
| **Low** | 0–24 | `positive` `#197849` (Lyft mint70) | `#C5EED2` (mint10) | `#5ECA8F` | 5.4:1 on white |
| **Moderate** | 25–49 | `caution` `#8A5A00` (Lyft amber, darkened for AA) | `#FFE1B0` (yellow10) | `#FFC249` | 5.1:1 on white |
| **High** | 50–74 | `warning` `#C13800` (Lyft orange60) | `#FFDED5` (orange10) | `#FFA489` | 4.9:1 on white |
| **Severe** | 75–100 | `negative` `#C81534` (Lyft red60) | `#FFDEDD` (red10) | `#FF999A` | 5.9:1 on white |

**Colour-blind safety:** the four bands differ in lightness monotonically (49 % → 42 % → 38 % → 35 %) *and* every `RiskBadge` carries a distinct glyph (check / exclamation-in-circle / exclamation-in-triangle / filled-triangle) *and* the numeric score. Colour is never the only channel.

### 2.2.5 Other semantics

| Token | Hex |
|---|---|
| `interactive` | `#6542BE` (= `fearlessDark`) |
| `interactiveText` | `#6542BE` |
| `focusRing` | `rgba(101, 66, 190, 0.15)`, 4 pt spread (Zip §7.2) |
| `focusOutline` | `#6542BE`, 2 pt, 3 pt offset |
| `strokeHairline` | `#1A0826` @ 12 % |
| `strokeStrong` | `#1A0826` @ 45 % |
| `scrim` | `#1A0826` @ 32 % |
| `error` | `#B00020` (Zip's verified `--error`) — used for form validation only; risk uses `negative` |

### 2.2.6 Interaction overlays

Lyft §1.6, applied on top of the base fill — **not** colour swaps:

| State | On light surfaces | On saturated/dark fills |
|---|---|---|
| Pressed | `#1A0826` @ 10 % | `#FFFFFF` @ 22 % |
| Selected wash | `#1A0826` @ 6 % | `#FFFFFF` @ 14 % |
| Disabled | **`#FFFFFF` @ 62 % veil over the whole component** | same |

Zip's `opacity: 0.4` disabled is rejected in favour of Lyft's 62 % white veil (Lyft §1.6: *"Disabled is implemented as a 62% white veil, not a grey swap — worth copying"*), because a veil preserves the shape's silhouette on a busy 3D stage where an opacity drop would disappear.

```swift
// Ledge/DesignSystem/Tokens/Colors.swift
public enum LColor {
    public static let ink               = Color(hex: 0x1A0826)
    public static let bgPrimary         = Color(hex: 0xFFFFFA)
    public static let bgSecondary       = Color(hex: 0xF1F0EC)
    public static let surface           = Color.white
    public static let surfaceSecondary  = Color(hex: 0x1A0826).opacity(0.06)
    public static let textPrimary       = Color(hex: 0x1A0826)
    public static let textSecondary     = Color(hex: 0x1A0826).opacity(0.70)
    public static let textTertiary      = Color(hex: 0x1A0826).opacity(0.58)
    public static let fearless          = Color(hex: 0xAA8FFF)   // dark grounds ONLY
    public static let fearlessDark      = Color(hex: 0x6542BE)   // interactive
    public static let fearlessLightest  = Color(hex: 0xEDE6FF)
    public static let yuzu              = Color(hex: 0xE6FE72)
    public static let positive          = Color(hex: 0x197849)
    public static let caution           = Color(hex: 0x8A5A00)
    public static let warning           = Color(hex: 0xC13800)
    public static let negative          = Color(hex: 0xC81534)
    public static let scrim             = Color(hex: 0x1A0826).opacity(0.32)
    public static let shadow            = Color(hex: 0x1A0826)
}
```

## 2.3 Spacing

**Base unit 4 pt, primary rhythm 8 pt.** Both systems agree (Zip §4, Lyft §3).

| Token | pt | Use |
|---|---|---|
| `s1` | 2 | Icon nudges, badge insets |
| `s2` | 4 | Title↔subtitle gap inside a row |
| `s3` | 8 | Icon↔label, chip inner gap, gap between stacked cards |
| `s4` | 12 | Compact card padding, row vertical padding, field padding |
| `s5` | **16** | **Screen gutter, card padding, list-row inset, sheet gutter** |
| `s6` | 20 | Large-sheet horizontal padding |
| `s7` | **24** | Section spacing, sheet top padding below grabber, **hero-screen gutter** |
| `s8` | 32 | Major section break |
| `s9` | 40 | Empty-state breathing room, space above a docked CTA block |
| `s10` | 48 | Hero blocks, onboarding vertical rhythm |
| `s11` | 64 | Onboarding top offset |

**Layout constants.**
- Screen gutter: **16 pt** (content screens) / **24 pt** (S-02, S-05, empty states, S-20).
- List-row content inset: 16 leading, 16 trailing. Divider inset 16 leading, 0 trailing — **or omitted**, which is the default (Lyft prefers whitespace + tinted cards over rules).
- Docked CTA: 16 pt top padding, 16 pt sides, **16 pt + safe area** bottom.
- Vertical gap between stacked cards: **8 pt**.
- Nav bar content height: **56 pt** + safe area.
- Tab bar: standard 49 pt; selected `fearlessDark` on `bgPrimary`, unselected `gray700`.

## 2.4 Radii

| Token | pt | Applied to |
|---|---|---|
| `rXs` | 4 | Tags, progress-bar caps, tiny badges |
| `rSm` | 8 | Inline images, small thumbnails, the intensity-ring container |
| `rMd` | **12** | Toasts, map-style overlay chips, dense cards, object thumbnails |
| `rLg` | **16** | **Cards — the default** |
| `rXl` | **20** | Dialogs |
| `r2Xl` | **24** | **Bottom-sheet top corners**, transport bar, illustration containers |
| `rFull` | 999 | **All buttons, all chips, avatars, circular controls, toggles, badges** |

**Binding:** `rFull` on every button and chip (Lyft §4). Cards are 16. Sheets are 24, top only, bottom 0.

## 2.5 Elevation

Lyft's two-layer geometry (Lyft §5) with Zip's aubergine shadow colour (Zip §6: *"Shadow base color: `rgba(26, 8, 38, 0.1)` — note it is the brand aubergine at 10%, not black. Every shadow in the system is purple-tinted."*).

SwiftUI has one shadow per modifier, so each level is expressed as a stacked pair.

| Level | Ambient | Key | Use |
|---|---|---|---|
| `e1` | `ink@12%` r0.5 y0 | `ink@8%` r1 y1 | Dividers-as-cards, segmented thumb |
| `e2` | `ink@12%` r0.5 y0 | `ink@16%` r1.5 y2 | List cards |
| `e3` | `ink@12%` r0.5 y0 | `ink@16%` r2 y2 | Chips over the stage, the hero action card |
| `e4` | `ink@12%` r0.5 y0 | `ink@16%` r3 y3 | Floating circular controls |
| `e5` | `ink@12%` r0.5 y0 | `ink@16%` r4 y4 | Sticky CTA bar, transport bar |
| `e6` | `ink@12%` r0.5 y0 | `ink@16%` r5 y6 | Toasts |
| `e8` | `ink@12%` r9 y6 | `ink@16%` r10 y14 | Dialogs, full modals |
| **`panel`** | `ink@12%` r0.5 y0 | **`ink@16%` r7 y0** | **The bottom sheet — omnidirectional glow, not a drop shadow.** Lyft §6.4: the sheet appears to float off the stage in all directions. |

CSS blur → SwiftUI radius conversion is `blur ÷ 2` throughout (Zip §6).

One additional device, taken from Zip §6 and reserved for illustration/hero moments only: the **hard offset shadow** `-12, +12, blur 0` in `fearless`. Used on exactly two things: the onboarding hero artifacts (S-02) and the share card (S-21).

## 2.6 Motion

Lyft's tokens verbatim (Lyft §8), plus Zip's colour rule.

```swift
// Ledge/DesignSystem/Tokens/Motion.swift
public enum LMotion {
    public static let quick      = 0.10
    public static let short      = 0.20
    public static let medium     = 0.30
    public static let mediumExit = 0.25
    public static let long       = 0.35
    public static let longExit   = 0.30

    public static let enter  = UnitCurve.bezier(.init(x: 0,    y: 0), .init(x: 0.15, y: 1))
    public static let exit   = UnitCurve.bezier(.init(x: 0.45, y: 0), .init(x: 1,    y: 1))
    public static let change = UnitCurve.bezier(.init(x: 0.45, y: 0), .init(x: 0.15, y: 1))

    public static let sheetSnap    = Animation.timingCurve(0.45, 0, 0.15, 1, duration: medium)
    public static let sheetPresent = Animation.timingCurve(0,    0, 0.15, 1, duration: long)
    public static let sheetDismiss = Animation.timingCurve(0.45, 0, 1,    1, duration: longExit)
    public static let press        = Animation.timingCurve(0.45, 0, 0.15, 1, duration: quick)
    /// Zip §9: colour is deliberately NOT eased.
    public static let colorOnly    = Animation.linear(duration: 0.25)
    /// Zip §9: staggered list entry.
    public static let staggerStep  = 0.125
}
```

| Interaction | Duration | Curve |
|---|---|---|
| Button press scale 1.0 → **0.97** | 100 | `change` |
| Button release | 200 | `change` |
| Segmented thumb, switch | 200–250 | `change` |
| Chip select, checkbox draw | 200 | `enter` |
| Sheet detent snap on release | **300** | `change` |
| Sheet present / dismiss | **350 / 300** | `enter` / `exit` |
| Scrim in / out | 300 / 250 | `enter` / `exit` |
| Sheet content swap (crossfade + 8 pt rise) | 300 / 250 | `enter` / `exit` |
| Toast in / out | 300 / 250 | `enter` / `exit` |
| Stage camera re-frame | 350–500 | `change` |
| **Any colour-only change** | **250** | **`linear`** |
| Staggered hazard-row entry | 125 ms between rows | `enter` |
| Selected-row grow (S-13) | 250 | `change` |

**Sheet drag physics** (Lyft §8, binding): while the finger is down the sheet tracks 1:1 with **no easing whatsoever**. On release, project the gesture 250 ms forward and snap to the nearest detent, animated with `change`/300 ms. Rubber-band past max at `d' = d × 0.55`. Never animate a drag-tracked sheet with a duration curve.

**Reduce Motion:** replace all translations with 200 ms opacity crossfades; disable the press scale; disable the stage camera director; keep object physics.

## 2.7 Components

All heights are exact and binding. Minimum tap target 44 × 44 everywhere.

### 2.7.1 `LButton`

Shape: **pill, `cornerRadius = height / 2`.** No shadow in flow; `e5` only on the sticky bottom bar *container*.

| Variant | Size | Height | H padding | Fill | Label | Border |
|---|---|---|---|---|---|---|
| `.primary` | `.large` | **56** | 24 | `fearlessDark` `#6542BE` | `rowTitle` 17/500 `#FFFFFA` | none |
| `.primary` | `.medium` | **48** | 20 | same | `rowTitleSm` 15/500 | none |
| `.primary` | `.small` | **36** | 16 | same | `rowTitleXs` 13/500 | none |
| `.primaryOnInk` | `.large` | 56 | 24 | `#411361` | `#FFFFFA` | none |
| `.secondary` | `.large`/`.medium` | 56 / 48 | 24 / 20 | `fearlessLightest` `#EDE6FF` | `#411361` | none |
| `.outline` | `.large`/`.medium` | 56 / 48 | 24 / 20 | clear | `fearlessDark` | **1.5 pt** `fearlessDark` |
| `.tertiary` | — | 44 | 12 | clear | `interactiveText` `#6542BE` | none |
| `.neutral` | `.medium` | 48 | 20 | `surfaceSecondary` | `textPrimary` | none |
| `.destructive` | `.large` | 56 | 24 | `negative` `#C81534` | `#FFFFFF` | none |
| `.iconCircle` | — | **48 × 48** | — | `surface`, `e4` | 24 pt glyph `textPrimary` | none |
| `.accent` (mitigation only) | `.medium` | 48 | 20 | `yuzu` `#E6FE72` | `ink` `#1A0826` | none |

Icon + label gap: **8 pt**. Icon-only buttons are square. Declare `border: 1.5pt clear` on every variant so outline/focus swap colour without reflow (Zip §6).

States: pressed = overlay + scale 0.97/100 ms; disabled = 62 % white veil, no interaction; loading = label replaced by a 20 pt indeterminate ring in the label colour, width preserved.

```swift
public struct LButton: View {
    public enum Variant { case primary, primaryOnInk, secondary, outline,
                               tertiary, neutral, destructive, accent }
    public enum Size { case small, medium, large }
    public init(_ title: String, icon: String? = nil,
                variant: Variant = .primary, size: Size = .large,
                isLoading: Bool = false, fullWidth: Bool = true,
                action: @escaping () -> Void)
}
public struct LIconButton: View {
    public init(_ systemName: String, diameter: CGFloat = 48,
                style: Style = .floating, action: @escaping () -> Void)
}
```

### 2.7.2 `LCard`

Radius **16**, fill `surface`, `e2`; **or** the very-Lyft variant: no shadow and a `surfaceSecondary` tinted fill when the card sits on `bgPrimary`. Inner padding **16** (12 dense, 24 hero). Card title `headline2`, body `body2` `textSecondary`, gap 4. Selected state: **1.5 pt `ink` border** — selection is expressed with ink, not colour (Lyft §6.2). `fearlessDark` strokes are reserved for form controls.

```swift
public struct LCard<Content: View>: View {
    public enum Fill { case surface, tinted, ink, band(RiskBand) }
    public init(fill: Fill = .surface, padding: CGFloat = 16,
                isSelected: Bool = false, @ViewBuilder content: () -> Content)
}
```

### 2.7.3 `LRow`

| Property | Value |
|---|---|
| Height | **56** single-line · **72** two-line · **88** with a 56 pt thumbnail |
| Inset | 16 leading / 16 trailing |
| Leading icon | 24 × 24, 16 gap to text |
| Leading thumbnail | 56 × 56, `rMd` 12 |
| Title | `rowTitle` 17/24/500 `textPrimary` |
| Subtitle | `body3` 13/18/400 `textTertiary` |
| Title↔subtitle gap | 2 |
| Trailing value | `value1Heavy` 15/21/500, right-aligned, tabular |
| Chevron | 16 × 16 `textTertiary` |
| Divider | 1 pt `strokeHairline`, inset 16 leading — or omitted (default) |
| Pressed | full-row `ink` @ 10 % wash |

### 2.7.4 `LSheet` — the central component

Ledge's whole viewer/simulate/report experience is one sheet. Implemented as a **custom sheet**, not `presentationDetents`, because we need (a) 1:1 drag tracking with velocity projection, (b) the stage camera's bottom inset to equal the sheet height continuously, and (c) content swaps without a present/dismiss cycle. `presentationDetents` cannot do (b).

- Full-bleed width. Top corners **24**, bottom **0**.
- Fill `surface`. Shadow: **`panel`** — omnidirectional.
- Scrim `#1A0826` @ 32 %, fading in only past the `medium` detent, 300 ms `enter`.
- **Grabber**: 36 × 4 pt, radius 2, `ink` @ 20 %, centred, 8 pt from top.
- **Header**: 24 pt top padding below grabber, 16 pt gutters. Title `headline2` (or `title3` for a hero sheet), optional trailing action in `interactiveText` `label1Heavy`.
- **Content**: scrollable. Scroll engages only at the top detent; below that, drag moves the sheet.
- **Footer / CTA dock**: pinned, non-scrolling. 16 top / 16 sides / 16 + safe area bottom. Contains the 56 pt primary pill. A 1 pt `strokeHairline` top rule appears **only once content scrolls under it**.

**Detents** (fractions of screen height):

| Detent | Height | Used by |
|---|---|---|
| `.peek` | **180 pt** fixed | S-12 idle |
| `.medium` | **0.58** | S-13 configurator, S-10 review |
| `.large` | **0.92** (top inset 44 pt; stage stays visible) | S-15 report, S-16 detail |
| `.hidden` | 0 | S-14 (transport bar replaces it) |

```swift
public struct LSheet<Header: View, Content: View, Footer: View>: View {
    public enum Detent: Hashable { case peek, medium, large, hidden }
    @Binding public var detent: Detent
    public let allowed: Set<Detent>
    /// Continuously reports the sheet's top edge in screen coords so the stage
    /// camera can keep its subject framed in the visible area. Lyft §7.1.
    public let onHeightChange: (CGFloat) -> Void
}
```

### 2.7.5 `LSelectRow` — the Zip selection pattern

Used by S-13's intensity list and S-07's structure picker. **This is the signature interaction.**

| Property | Unselected | Selected |
|---|---|---|
| Background | `surface` | `fearlessLightest` `#EDE6FF` |
| Border | none | **1 pt `fearless` `#AA8FFF`** |
| Radius | 0 (flush inside the containing card) | **16** |
| Height | **64** | **78** |
| Horizontal extent | inside the card | **overhangs the card by 8 pt each side** |
| Leading indicator | 44 pt segmented ring, 2 pt stroke, `fearlessLight` | 48 pt ring, arcs filled `#8C6FE8` |
| Label | `rowTitle` 17/500 `textSecondary` | **`title3` 28/600 `textPrimary`** |
| Subtitle | `body3` `textTertiary` | `body2` `textSecondary` |

Transition: 250 ms `change` for the frame and type size; 250 ms `linear` for the colours. Zip §7.4: *"selection is expressed through size and containment, not just color."*

### 2.7.6 `RiskBadge`

The most-used component in the app. Capsule (`rFull`).

| Size | Height | H padding | Content |
|---|---|---|---|
| `.small` | 20 | 6 | Glyph 12 pt only |
| `.medium` | 24 | 10 | Glyph 14 + score, `label2Heavy` |
| `.large` | 32 | 14 | Glyph 16 + band word + score, `rowTitleXs` |

Fill = band surface tint; label + glyph = band ink. E.g. Severe medium = `#FFDEDD` fill, `#C81534` ink, filled-triangle glyph, "90".

```swift
public enum RiskBand: String, Codable, Sendable, CaseIterable, Comparable {
    case low, moderate, high, severe
    public var label: String            // "Low" | "Moderate" | "High" | "Severe"
    public var glyph: String            // SF Symbol name
    public var ink: Color
    public var surface: Color
    public var scoreRange: ClosedRange<Int>
    public static func from(score: Int) -> RiskBand
}
public struct RiskBadge: View {
    public init(_ band: RiskBand, score: Int? = nil, size: Size = .medium)
}
```

### 2.7.7 `LChip`

Height **36**, `rFull`, H padding 16 (12 with a leading 16 pt icon), gap 8 between chips. Unselected: 1 pt `strokeHairline`, clear fill, `rowTitleXs` `textPrimary`. Selected: fill **`ink`**, label `#FFFFFA` (ink-selection again). Soft variant: `fearlessLightest` fill + `#411361` label.

### 2.7.8 `LSegmented`

Track height **40**, `rFull`, fill `surfaceSecondary`, 3 pt internal padding. Thumb height 34, `rFull`, fill `surface`, `e1`. Labels `rowTitleXs` 13/500; selected `textPrimary`, unselected `textTertiary`. Thumb slides 250 ms `change`; labels crossfade 200 ms.

### 2.7.9 Form controls

| Control | Spec |
|---|---|
| **Switch** | Track 51 × 31 `rFull`. Off `gray500` `#C6C3C5`; on `fearlessDark` `#6542BE`. Thumb 27 pt white, `e1`, 2 pt inset, travel 20 pt / 200 ms `change`. |
| **Checkbox** | 24 × 24, radius **6**. Unchecked 1.5 pt `strokeStrong`. Checked: fill `fearlessDark`, 2 pt white check drawn over 200 ms. |
| **Radio** | 24 × 24 circle, 1.5 pt `strokeStrong`; selected = 1.5 pt `fearlessDark` ring + 12 pt dot, dot scales 0→1 / 200 ms `enter`. |
| **`LTextField`** | Height **56**, radius **12**, fill `surfaceSecondary`. Floating label `label2` `textTertiary`; value `body1` 17/400. Focus: 1.5 pt `fearlessDark` border + `focusRing`. Error: 1.5 pt `error` + `label2` message in `error`. |
| **`LStepper`** | 40 pt circular −/+, `surfaceSecondary` fill, value `rowTitle` 17/500 between them, 16 pt gaps. |
| **`LSlider`** | Track 4 pt `rXs`, `gray300`; fill `fearlessDark`. Thumb 28 pt white circle, `e2`, 1 pt `strokeHairline`. Live value shown above in `display2` with rolling digits. |

### 2.7.10 `LIntensityRing`

Ledge-specific, derived from Zip's segmented payment ring (§7.6). Circular, **2 pt stroke**, diameter 44 (unselected) / 48 (selected), divided into **10 arcs** (MMI I–X) with ~10° gaps. Arcs ≤ the value are filled `#8C6FE8`; above, `fearlessLight` `#DBCCFF`. Roman numeral centred, `rowTitleSm` weight 500. When used in the S-14 live meter, the fill animates arc-by-arc with a 250 ms linear colour transition as the running PGA crosses each bin edge.

### 2.7.11 States

- **`LEmptyState`**: centred; 120 pt lavender-on-`fearlessLightest` spot illustration; `headline2` title; `body2` `textSecondary` supporting line, max 2 lines, 280 pt max width; optional single 48 pt `.secondary` button. Gutter 24.
- **`LErrorState`**: same skeleton; illustration tinted `negative` surface; title `headline2`; body names the failure in plain language; primary action is always a retry.
- **`LSkeleton`**: `surfaceSecondary` blocks, 1200 ms shimmer sweeping left→right, `rSm`/`rMd` matching the real content's radius. Never a spinner in a sheet header (Lyft §7.3).
- **`LToast`**: radius **12**, fill `#473A40`-equivalent `inkElevated`, text `body2` `#FFFFFA`, `e6`, 16 pt padding, 16 pt from edges, in 300 `enter` / out 250 `exit`.
- **`LDialog`**: radius **20**, 24 pt padding, `e8`, centred, max width 340 pt. Title `headline2`, body `body2` `textSecondary`, buttons **stacked full-width 48 pt with 8 pt gap, primary on top, tertiary below** (Lyft §7.4 — never side-by-side).

### 2.7.12 The 3D stage chrome

- The stage is **always `ink` `#1A0826`** with a subtle radial vignette to `#0F0417`. It is the one surface that ignores light/dark mode.
- Room geometry: walls `#3A2C48` matte, floor `#2A1B38`, objects PBR with per-archetype base colours drawn from a warm palette (`#8A6A4E` wood, `#B9B2B4` metal, `#6E6A72` plastic, `#D9D5E0` ceramic, `#5C5460` upholstery) at roughness 0.55–0.75, metallic 0 except metal.
- Selection outline: **2 pt `fearless` `#AA8FFF`** — the one place the hero purple appears in 3D, and it is on a dark ground, satisfying the contrast rule.
- Hazard highlight in the report state: the object's grounding shadow is tinted to its band colour at 40 %.
- Floating controls over the stage use `.iconCircle` at `e4` and translate with the sheet.

## 2.8 Iconography

SF Symbols throughout, weight `.medium`, rendered at 16 / 20 / 24 pt. Two custom glyph sets shipped as SVG-derived `Image`s in the asset catalogue: (a) the four risk glyphs, (b) the mitigation hardware diagrams (bracket, strap, putty, latch, tether, anti-tip kit, stud finder) at 120 pt, drawn as 2 pt-stroke line art in `ink` with a single `fearlessLightest` fill plane.

## 2.9 Enforcement

A SwiftLint custom-rules file plus one unit test enforce the non-negotiables:

1. `no_raw_colors` — `Color(red:`, `Color(hex:` and `.opacity(` on a literal are banned outside `Tokens/`.
2. `no_system_font` — `.font(.system` is banned outside `Tokens/`.
3. `hero_purple_on_light` — a unit test walks every `LFont.Style` × background pairing used in the component previews and asserts contrast ≥ 4.5:1, which mechanically prevents `fearless` on light.
4. `yuzu_budget` — a snapshot test asserts Yuzu occupies < 6 % of pixels on every non-celebration screen.
5. `radius_language` — a test asserts every `LButton` and `LChip` preview renders with `cornerRadius == height / 2`.

---

# 3. Architecture

## 3.1 Folder layout

One app target, one test target, no SPM sub-packages (they cost more in Xcode-project churn than they buy for a 4-engineer, 3-week build). Boundaries are enforced by folder + protocol, and by the rule that `Core/` may never `import SwiftUI`.

```
Ledge/
├── App/
│   ├── LedgeApp.swift                    @main
│   ├── RootView.swift                    tab shell + first-run routing
│   ├── AppRouter.swift                   @Observable navigation state
│   ├── CompositionRoot.swift             builds the live LedgeEnvironment
│   └── LedgeEnvironment.swift            the injected service bundle
├── DesignSystem/
│   ├── Tokens/       Colors.swift  Typography.swift  Spacing.swift
│   │                 Radii.swift   Elevation.swift   Motion.swift  Haptics.swift
│   ├── Components/   LButton.swift LCard.swift LRow.swift LSheet.swift
│   │                 LSelectRow.swift RiskBadge.swift LChip.swift LSegmented.swift
│   │                 LTextField.swift LStepper.swift LSlider.swift LSwitch.swift
│   │                 LIntensityRing.swift LStates.swift LToast.swift LDialog.swift
│   │                 LStatRow.swift LDisclosure.swift LProgressRing.swift
│   └── Previews/     one #Preview per component, light + Dynamic Type xxxL
├── Features/
│   ├── Onboarding/   OnboardingView.swift  OnboardingModel.swift          (S-02)
│   ├── Account/      SignInView.swift ProfileView.swift AccountModel.swift (S-03, S-04)
│   ├── Permissions/  PermissionPrimerView.swift                            (S-05)
│   ├── Library/      LibraryView.swift LibraryModel.swift RoomRow.swift    (S-06)
│   ├── ScanSetup/    BuildingContextView.swift BuildingContextModel.swift  (S-07)
│   ├── Scan/         ScanView.swift ScanModel.swift RoomCaptureRepresentable.swift
│   │                 ScanHUD.swift ScanReviewView.swift UnsupportedView.swift (S-08..S-10)
│   ├── Processing/   ProcessingView.swift ProcessingModel.swift            (S-11)
│   ├── Stage/        StageView.swift StageModel.swift StageDirector.swift
│   │                 RoomSceneBuilder.swift                                (the z0 layer)
│   ├── Viewer/       ViewerSheet.swift ViewerModel.swift                   (S-12)
│   ├── Configurator/ ConfiguratorSheet.swift ConfiguratorModel.swift       (S-13)
│   ├── Simulation/   SimulationOverlay.swift SimulationModel.swift TransportBar.swift (S-14)
│   ├── Results/      ResultsSheet.swift ResultsModel.swift HazardRow.swift (S-15)
│   ├── ObjectDetail/ ObjectDetailSheet.swift ObjectDetailModel.swift
│   │                 MitigationCard.swift                                  (S-16)
│   ├── FixItPlan/    FixItPlanView.swift FixItPlanModel.swift              (S-17)
│   ├── Settings/     SettingsView.swift SettingsModel.swift MethodView.swift (S-19, S-20)
│   └── Share/        ShareCardRenderer.swift ExportService.swift           (S-21)
├── Core/                                   ← NEVER imports SwiftUI
│   ├── Model/        ScannedRoom.swift ScannedObject.swift PhysicalProfile.swift
│   │                 BuildingContext.swift SimulationConfig.swift
│   │                 SimulationResult.swift RiskAssessment.swift Mitigation.swift
│   │                 UserProfile.swift Identifiers.swift
│   ├── Seismic/      GroundMotion.swift IntensityScale.swift              ← EXISTS
│   │                 AccelerogramSynthesizer.swift RigidBlockSolver.swift ← EXISTS
│   │                 FloorAmplification.swift RecordLibrary.swift
│   ├── Physics/      SimulationScenario.swift AnalyticVerdictEngine.swift
│   │                 EnsembleRunner.swift
│   ├── Stage3D/      RealityStage.swift BaseExcitationDriver.swift
│   │                 OutcomeReconciler.swift StageCalibration.swift   ← imports RealityKit only
│   ├── Scanning/     RoomScanning.swift LiveRoomScanner.swift ReplayRoomScanner.swift
│   │                 ScanFramePump.swift RoomGeometry.swift ScanQualityGate.swift
│   ├── Understanding/GeometryPass.swift VisionPass.swift PriorDatabase.swift
│   │                 ObjectLLMClient.swift PropertyMerger.swift
│   │                 ObjectProfileBuilder.swift CropStore.swift
│   ├── Risk/         RiskScorer.swift MitigationCatalog.swift StrikeZone.swift
│   ├── Persistence/  RoomStore.swift RoomPackage.swift FileSystemClient.swift
│   │                 LibraryIndex.swift CloudSync.swift
│   ├── Account/      AccountService.swift AppleAuthClient.swift KeychainClient.swift
│   └── Services/     Clock.swift TelemetryStore.swift FeatureFlags.swift
│                     SettingsStore.swift NetworkClient.swift
└── Resources/
    ├── Fonts/                              Inter, Instrument Sans          ← EXISTS
    ├── Assets.xcassets/
    ├── Data/         priors.json  mitigations.json  sources.json
    │                 records/elcentro-1940-ns.json  records/northridge-sylmar-360.json
    │                 records/kobe-jma-000.json
    └── Fixtures/     demo-bedroom.capturedroom.json
                      demo-living.capturedroom.json
                      demo-studio.capturedroom.json
Tests/
├── Seismic/          GmiceTests RigidBlockSolverTests AccelerogramTests
│                     FloorAmplificationTests
├── Physics/          AnalyticVerdictEngineTests EnsembleTests
│                     RealityKitAgreementTests HeadlessSimulation.swift
├── Understanding/    GeometryPassTests PriorDatabaseTests PropertyMergerTests
│                     LLMSchemaTests AdversarialLLMTests
├── Risk/             RiskScorerTests MitigationCatalogTests
├── Persistence/      RoomStoreTests MigrationTests
├── Fixtures/         (symlinked JSON + recorded LLM responses)
└── UI/               SnapshotTests DesignSystemLintTests
```

## 3.2 The data model

All types are `Codable`, `Sendable`, `Equatable`, and live in `Core/Model/`. **No type in `Core/Model` imports RoomPlan** — RoomPlan types are converted at the boundary (`Core/Scanning/RoomGeometry.swift`) so the model is decodable on any platform and in any test.

### 3.2.1 Identifiers

```swift
public struct RoomID:   Hashable, Codable, Sendable { public let raw: UUID }
public struct ObjectID: Hashable, Codable, Sendable { public let raw: UUID }
public struct RunID:    Hashable, Codable, Sendable { public let raw: UUID }
```

RoomPlan's own UUIDs are **not stable across scans and are regenerated by `RoomBuilder`** (RoomPlan research §9.1 item 8). We mint our own and keep RoomPlan's as `sourceIdentifier` for within-session joins only.

### 3.2.2 The room

```swift
public struct ScannedRoom: Codable, Sendable, Identifiable, Equatable {
    public static let currentSchemaVersion = 1

    public var id: RoomID
    public var schemaVersion: Int
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date

    /// RoomPlan's own schema version, recorded so a future decode failure is explicable.
    public var capturedRoomVersion: Int
    public var building: BuildingContext
    public var geometry: RoomGeometrySnapshot
    public var objects: [ScannedObject]
    public var quality: ScanQuality
    public var assets: RoomAssets
    /// Most recent completed run, denormalised for the library row.
    public var latestRun: RunSummary?
}

public struct RoomGeometrySnapshot: Codable, Sendable, Equatable {
    public var floorY: Float
    public var canonicalYaw: Float
    public var floorPolygon: [SIMD2<Float>]        // world XZ, floor-projected
    public var floorAreaM2: Float
    public var ceilingHeightM: Float               // inferred from wall height
    public var walls:    [WallSpan]
    public var openings: [OpeningSpan]             // doors + windows + openings
    public var sections: [RoomSectionSpan]
}

public struct WallSpan: Codable, Sendable, Equatable {
    public var sourceIdentifier: UUID
    public var a: SIMD2<Float>, b: SIMD2<Float>    // endpoints in world XZ
    public var heightM: Float
    public var isComplete: Bool                    // completedEdges.count == 4
    public var confidence: ConfidenceLevel
}

public struct OpeningSpan: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case door, openDoor, window, opening }
    public var kind: Kind
    public var hostWall: UUID?                     // parentIdentifier
    public var center: SIMD3<Float>
    public var widthM: Float, heightM: Float
    public var sillHeightM: Float
    /// Doorway clear width for the egress factor (§6.3 f4).
    public var clearWidthM: Float { widthM }
}

public struct RoomSectionSpan: Codable, Sendable, Equatable {
    public enum Label: String, Codable, Sendable {
        case livingRoom, bedroom, bathroom, kitchen, diningRoom, unidentified
    }
    public var label: Label
    public var center: SIMD3<Float>
}

public enum ConfidenceLevel: Int, Codable, Sendable, Comparable {
    case low = 0, medium = 1, high = 2
}

public struct ScanQuality: Codable, Sendable, Equatable {
    public var wallCompleteness: Double            // 0…1
    public var highConfidenceFraction: Double      // 0…1
    public var objectCount: Int
    public var durationSeconds: Double
    public var thermalStatePeak: Int               // ProcessInfo.ThermalState.rawValue
    public var isDegraded: Bool                    // user continued past a failed gate
    public var failedChecks: [String]
}

public struct RoomAssets: Codable, Sendable, Equatable {
    public var usdzFilename: String?               // "room.usdz"
    public var metadataFilename: String?           // "room-metadata.json"
    public var rawScanFilename: String?            // "raw.capturedroomdata.json"
    public var capturedRoomFilename: String        // "room.capturedroom.json"
    public var thumbnailFilename: String?          // "thumbnail.heic"
    public var cropFilenames: [ObjectID: String]   // "crops/<uuid>.jpg"
}
```

### 3.2.3 Building context

```swift
public struct BuildingContext: Codable, Sendable, Equatable {
    public enum Structure: String, Codable, Sendable, CaseIterable {
        case woodFrame, concreteOrMasonry, steelFrame
        /// ASCE 7-16 Eq. 12.8-7, h in metres.
        var ct: Double { switch self {
            case .woodFrame, .concreteOrMasonry: 0.0488
            case .steelFrame: 0.0724 } }
        var x: Double  { self == .steelFrame ? 0.8 : 0.75 }
    }
    public enum FloorFinish: String, Codable, Sendable, CaseIterable {
        case carpet, hardwood, tile, vinylLaminate, concrete
    }
    public var storey: Int                 // 1-based; the storey the room is on
    public var totalStoreys: Int
    public var structure: Structure
    public var floorFinish: FloorFinish
    public var soil: SoilClass             // existing type, Core/Seismic
    public var isBedroom: Bool             // derived from RoomSectionSpan, user-overridable
    public var isChildOccupied: Bool       // crib/toddler-bed detected or user-set

    /// Assumed storey height, metres. Residential default.
    public var storeyHeightM: Double { 3.0 }
    public var buildingHeightM: Double { Double(totalStoreys) * storeyHeightM }
    public var attachmentHeightM: Double { Double(storey - 1) * storeyHeightM }
    public var zOverH: Double { totalStoreys <= 1 ? 0 : attachmentHeightM / buildingHeightM }
}
```

### 3.2.4 The object

```swift
public struct ScannedObject: Codable, Sendable, Identifiable, Equatable {
    public var id: ObjectID
    public var sourceIdentifier: UUID
    public var parentSourceIdentifier: UUID?       // RoomPlan hierarchy (chair→table)

    // --- geometry, from LiDAR: authoritative, never overridden ---
    public var roomPlanCategory: RoomPlanCategory
    public var attributes: [RoomPlanAttribute]
    public var dimensions: SIMD3<Float>            // full extents, metres, local
    public var transform: simd_float4x4            // centred, world
    public var confidence: ConfidenceLevel
    public var sectionLabel: RoomSectionSpan.Label?

    // --- understanding, from §5 ---
    public var profile: PhysicalProfile
    public var evidence: ObjectEvidence

    // --- user edits ---
    public var override: ObjectOverride?

    // --- derived, cached ---
    public var displayName: String                 // profile.archetype.displayName, override wins
    public var footprintM2: Float { dimensions.x * dimensions.z }
    public var baseY: Float { transform.columns.3.y - dimensions.y / 2 }
    public var topY: Float  { transform.columns.3.y + dimensions.y / 2 }
}

public enum RoomPlanCategory: String, Codable, Sendable, CaseIterable {
    case storage, refrigerator, stove, bed, sink, washerDryer, toilet, bathtub,
         oven, dishwasher, table, sofa, chair, fireplace, television, stairs
    case unknown                                    // for @unknown default
}

public enum RoomPlanAttribute: String, Codable, Sendable {
    case chairDining, chairStool, chairSwivel, chairLegFour, chairLegStar,
         chairArmExisting, chairArmMissing, chairBackExisting, chairBackMissing,
         sofaRectangular, sofaLShaped, sofaLShapedExtension, sofaSingleSeat,
         tableCoffee, tableDining, tableRectangular, tableCircularElliptic, tableLShaped,
         storageCabinet, storageShelf
}
```

### 3.2.5 The physical profile — the output of §5, the input to §4

```swift
public struct PhysicalProfile: Codable, Sendable, Equatable {
    public var archetype: Archetype
    public var massKg: Double
    public var massLowKg: Double
    public var massHighKg: Double
    /// Height of the centre of mass as a fraction of object height, 0…1.
    public var comHeightFraction: Double
    public var material: MaterialClass
    public var secondaryMaterials: [MaterialClass]
    public var mounting: Mounting
    public var fragility: Fragility
    public var containsGlass: Bool
    public var contentsCanFallOut: Bool
    public var staticFriction: Double
    public var kineticFriction: Double
    /// Housner impact-restitution material factor η (§4.4.1 of the seismic doc).
    public var restitutionFactor: Double
    public var isAnchored: Bool
    public var isOnCastors: Bool
    /// For shelf/counter objects: metres from the object's leading face to the
    /// support's edge. `nil` for floor-standing objects.
    public var distanceToSupportEdgeM: Double?
    public var supportHeightM: Double              // 0 for floor-standing
    public var source: ProfileSource
    public var confidence: Double                  // 0…1
    public var notes: String?

    public enum ProfileSource: String, Codable, Sendable {
        case prior, onDeviceRefined, llmRefined, userOverride
    }
}

public enum Archetype: String, Codable, Sendable, CaseIterable {
    case bookshelfOpenLoaded, bookshelfOpenEmpty, bookshelfGlassDoors
    case dresser, wardrobe, nightstand, sideboardOrTVUnit, filingCabinet
    case kitchenBaseCabinet, kitchenUpperCabinet, chinaHutch
    case sofa, armchair, diningTable, coffeeTable, diningChair, officeChair
    case bed, crib, desk
    case refrigerator, stoveOven, dishwasher, washerDryer, microwave, waterHeater
    case toiletCeramic, bathtubAcrylic, bathtubCastIron, sinkFixture
    case flatPanelTV, monitor, speaker
    case pianoUpright, aquarium, floorLamp, tableLamp
    case mirrorWall, mirrorLeaning, framedPicture
    case vaseCeramic, vaseGlass, plantPotLarge, plantPotSmall, storageBin
    case fireplace, stairs
    case unknown

    public var displayName: String
    public var isWallMountedByNature: Bool
    public var isBuiltIn: Bool
}

public enum MaterialClass: String, Codable, Sendable, CaseIterable {
    case solidWood, engineeredWood, metal, plastic, glass,
         upholsteredFabric, leather, stoneOrCeramic, composite, unknown
}

public enum Mounting: String, Codable, Sendable, CaseIterable {
    case freestandingFloor, wallMounted, onTopOfFurniture,
         ceilingSuspended, builtInFixed, countertop, unknown
}

public enum Fragility: String, Codable, Sendable, CaseIterable {
    case robust, moderate, fragile, veryFragile
}

public struct ObjectEvidence: Codable, Sendable, Equatable {
    public var geometryHints: [String]             // "tall+shallow", "waist-high+deep"
    public var visionLabels: [LabeledConfidence]   // gated ClassifyImageRequest output
    public var ocrStrings: [String]
    public var llmRaw: LLMObjectProperties?        // stored verbatim for audit/telemetry
    public var llmDisagreement: Double?            // |llm.mass − prior.mass| / prior.mass
    public var cropFilename: String?
}

public struct LabeledConfidence: Codable, Sendable, Equatable {
    public var label: String
    public var confidence: Double
}

public struct ObjectOverride: Codable, Sendable, Equatable {
    public var archetype: Archetype?
    public var massKg: Double?
    public var isAnchored: Bool?
    public var isDeleted: Bool?
    public var displayName: String?
    public var isMitigated: Bool?
}
```

### 3.2.6 Simulation config and results

```swift
public struct SimulationConfig: Codable, Sendable, Equatable, Hashable {
    public enum Mode: Codable, Sendable, Equatable, Hashable {
        case intensity(MercalliIntensity)
        case magnitude(moment: Double, distanceKm: Double)
    }
    public enum MotionSource: String, Codable, Sendable, CaseIterable {
        case synthetic, elCentro1940, northridgeSylmar1994, kobeJMA1995
    }
    public var mode: Mode
    public var motionSource: MotionSource
    public var seed: UInt64
    public var ensembleSize: Int                   // 24 default; 1 for the preview path
    public var includeVertical: Bool               // true
    public var dt: Double                          // 0.005 s (200 Hz)
    public var solverSubsteps: Int                 // 8

    public static let `default` = SimulationConfig(
        mode: .intensity(.severe /* VIII */), motionSource: .synthetic,
        seed: 0x4C_45_44_47_45_00_00_01, ensembleSize: 24,
        includeVertical: true, dt: 0.005, solverSubsteps: 8)
}

public struct RunSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: RunID
    public var config: SimulationConfig
    public var completedAt: Date
    public var groundPGAInG: Double
    public var floorPGAInG: Double
    public var floorPGVCmS: Double
    public var floorAmplification: Double          // H_f
    public var mmi: Double
    public var hazardCount: Int
    public var worstBand: RiskBand
    public var bandHistogram: [RiskBand: Int]
}

public struct SimulationResult: Codable, Sendable, Equatable, Identifiable {
    public var id: RunID
    public var summary: RunSummary
    public var motion: GroundMotionDescriptor       // reproducible, not the samples
    public var objects: [ObjectOutcome]
}

/// Everything needed to regenerate the exact accelerogram, without storing 12 000 floats.
public struct GroundMotionDescriptor: Codable, Sendable, Equatable, Hashable {
    public var source: SimulationConfig.MotionSource
    public var seed: UInt64
    public var targetPGAInG: Double
    public var soil: SoilClass
    public var durationS: Double
    public var strongMotionDurationS: Double
    public var dt: Double
    public var name: String
}

public struct ObjectOutcome: Codable, Sendable, Equatable, Identifiable {
    public var id: ObjectID
    public var behaviour: RigidBlockSolver.Behaviour
    public var probabilityOverturn: Double          // fraction of the ensemble
    public var probabilityFallOff: Double
    public var probabilitySlideFar: Double          // slide_net > 0.15 m
    public var anchorDemandCapacityRatio: Double?   // wall-mounted only
    public var medianSlideNetM: Double
    public var medianSlidePathM: Double
    public var medianTipRatio: Double               // max|θ| / α, 0…1
    public var medianImpactEnergyJ: Double
    public var timeOfFailureS: Double?              // median over failing realisations
    public var impactCount: Int
    public var falloverReachM: Double
    public var risk: RiskAssessment
    /// The contract the RealityKit stage must satisfy. §4.7.
    public var displayContract: DisplayContract
}
```

### 3.2.7 Risk and mitigation

```swift
public struct RiskAssessment: Codable, Sendable, Equatable {
    public var likelihood: Double                  // L ∈ [0,1]
    public var consequence: Double                 // C ∈ [0,1]
    public var score: Int                          // 0…100
    public var band: RiskBand
    public var factors: [FactorContribution]
    public var modifiersApplied: [String]
    public var overrideApplied: String?            // e.g. "unstrapped gas water heater"
    public var headline: String                    // "Topples onto the bed"
    public var reason: String                      // one paragraph, plain language
}

public struct FactorContribution: Codable, Sendable, Equatable, Identifiable {
    public var id: String                          // "impactEnergy", "occupantExposure", …
    public var label: String
    public var weight: Double
    public var value: Double                       // f_i ∈ [0,1]
    public var points: Double                      // weight × value × 100
    public var explanation: String
}

public struct Mitigation: Codable, Sendable, Equatable, Identifiable {
    public var id: String                          // "anchor-tall-furniture"
    public var title: String
    public var femaReference: String               // "FEMA E-74 §6.4.1"
    public var summary: String
    public var detail: String
    public var hardware: [HardwareItem]
    public var minutes: Int
    public var estimatedCostUSD: Double
    public var difficulty: Difficulty              // .basic, .moderate, .professional
    public var diagramAsset: String
    /// How the mitigation changes the profile, so we can re-score honestly.
    public var effect: MitigationEffect
    public enum Difficulty: String, Codable, Sendable { case basic, moderate, professional }
}

public struct MitigationEffect: Codable, Sendable, Equatable {
    public var setsAnchored: Bool?
    public var frictionMultiplier: Double?          // e.g. anti-slip mat → μ = 1.10
    public var comHeightDelta: Double?              // e.g. "heavy items on bottom" → −0.08
    public var eliminatesFallOff: Bool?             // shelf lip
    public var removesObject: Bool?                 // "move it off the wall above the bed"
}

public struct HardwareItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String                        // "1/4in × 2-1/2in lag screw"
    public var quantity: Int
    public var approxCostUSD: Double
}

public struct FixItPlan: Codable, Sendable, Equatable {
    public var roomID: RoomID
    public var entries: [Entry]
    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        public var id: UUID
        public var objectID: ObjectID
        public var mitigationID: String
        public var addedAt: Date
        public var completedAt: Date?
    }
}
```

### 3.2.8 User profile

```swift
public struct UserProfile: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case anonymous, apple }
    public var kind: Kind
    public var userIdentifier: String?             // Apple's stable, opaque `user` string
    public var displayName: String?
    public var emailRelay: String?
    public var createdAt: Date
    public var iCloudSyncEnabled: Bool
    public var aiRefinementEnabled: Bool           // §5.7 opt-in, default FALSE
    public var aiConsentRecordedAt: Date?
    public var units: UnitPreference
}
public enum UnitPreference: String, Codable, Sendable { case metric, imperial }
```

## 3.3 Persistence — decision and justification

**Decision: Codable-to-disk, one `.ledgeroom` package directory per room, fronted by an `actor RoomStore` and a single `LibraryIndex.json` manifest. No SwiftData. No Core Data.**

Package layout:

```
Application Support/Ledge/
├── LibraryIndex.json                 { schemaVersion, [RoomIndexEntry] }
├── Profile.json                      UserProfile (non-secret parts)
├── Plans/<roomID>.json               FixItPlan
└── Rooms/<roomID>.ledgeroom/
    ├── room.json                     ScannedRoom            (~40–120 KB)
    ├── room.capturedroom.json        Apple's CapturedRoom   (~30–200 KB)
    ├── raw.capturedroomdata.json     Apple's CapturedRoomData (MBs, optional)
    ├── room.usdz                     exported geometry      (MBs, optional)
    ├── room-metadata.json            USDZ node → UUID sidecar
    ├── thumbnail.heic
    ├── crops/<objectID>.jpg          ~0.2 MP each
    └── runs/<runID>.json             SimulationResult
```

**Justification.**

1. **`CapturedRoom` cannot be modelled.** It is an opaque Apple struct containing `Measurement<UnitAngle>` and a heterogeneous existential array `[any CapturedRoomAttribute]`. It cannot be a SwiftData `@Model` property, cannot be a `@Attribute(.transformable)` without a custom `ValueTransformer` that would break on Apple's own schema changes, and would end up stored as `Data` anyway. At that point SwiftData is a relational engine wrapped around a blob — pure overhead.
2. **The payload is blobs, not rows.** A room is one document with several multi-megabyte binary attachments (USDZ, `CapturedRoomData`, 12 JPEGs). Filesystem is the correct storage for blobs; SQLite external-storage is a worse filesystem.
3. **Versioning is ours regardless.** Research (RoomPlan §8) is explicit: *"Apple has changed the encoded representation between OS releases; a `CapturedRoomData` blob written by an older OS is not guaranteed to decode/rebuild on a newer one."* We must therefore own an envelope with `schemaVersion` and tolerate decode failure per file. A SwiftData migration plan cannot express "this one attachment stopped decoding but the room is still fine"; a per-file `try?` can.
4. **Testability.** `RoomStore` depends on a `FileSystemClient` protocol; the test double is an in-memory dictionary. Every persistence test runs with zero I/O, zero `ModelContainer`, zero main-actor requirement. SwiftData's `ModelContext` is not `Sendable` and would fight Swift 6 strict concurrency throughout the pipeline.
5. **Atomicity is achievable.** Writes go to `<pkg>.tmp/`, then `FileManager.replaceItem` swaps the directory. A crash mid-save never corrupts a room.
6. **Export and sync are free.** A `.ledgeroom` directory is already a shareable document; `NSFileCoordinator` + `CKAsset`-per-file gives iCloud sync without a schema.
7. **No feature of SwiftData is wanted.** We never query across rooms (the library is ≤ a few dozen rooms, loaded from a 4 KB index), never relate entities relationally, never need undo/redo, and never need lazy faulting.

```swift
// Core/Persistence/RoomStore.swift
public protocol RoomStoring: Sendable {
    func loadIndex() async throws -> [RoomIndexEntry]
    func load(_ id: RoomID) async throws -> ScannedRoom
    func save(_ room: ScannedRoom) async throws
    func delete(_ id: RoomID) async throws
    func loadCapturedRoom(_ id: RoomID) async throws -> Data      // raw JSON bytes
    func writeAsset(_ data: Data, named: String, in id: RoomID) async throws -> URL
    func assetURL(_ named: String, in id: RoomID) -> URL
    func saveRun(_ result: SimulationResult, in id: RoomID) async throws
    func loadRun(_ run: RunID, in id: RoomID) async throws -> SimulationResult
    func loadPlan(_ id: RoomID) async throws -> FixItPlan
    func savePlan(_ plan: FixItPlan) async throws
}

public actor RoomStore: RoomStoring {
    public init(fs: any FileSystemClient, root: URL)
}

public protocol FileSystemClient: Sendable {
    func read(_ url: URL) throws -> Data
    func write(_ data: Data, to url: URL) throws
    func replaceDirectory(at: URL, with: URL) throws
    func remove(_ url: URL) throws
    func contents(of url: URL) throws -> [URL]
    func exists(_ url: URL) -> Bool
    func createDirectory(_ url: URL) throws
}
public struct LiveFileSystemClient: FileSystemClient { … }
public final class InMemoryFileSystemClient: FileSystemClient, @unchecked Sendable { … }
```

**Index entry** (what the library list needs without opening a package):

```swift
public struct RoomIndexEntry: Codable, Sendable, Identifiable, Equatable {
    public var id: RoomID
    public var name: String
    public var createdAt: Date, updatedAt: Date
    public var objectCount: Int
    public var thumbnailFilename: String?
    public var latestRun: RunSummary?
    public var schemaVersion: Int
}
```

**Recovery.** If `LibraryIndex.json` fails to decode, `RoomStore.loadIndex()` renames it and rebuilds by enumerating `Rooms/*.ledgeroom/room.json`. If a single `room.json` fails to decode, that room is listed as `RoomIndexEntry` with `name = "Damaged room"` and opening it offers only "Delete" or "Re-scan". **A corrupt file never crashes and never blocks the rest of the library.**

## 3.4 Migration policy

`ScannedRoom.schemaVersion` starts at 1. Migration is a chain of pure functions `(Data, from: Int) throws -> Data` in `Core/Persistence/Migrations.swift`, applied on read and re-persisted lazily. Adding an optional field with a default requires no migration (Swift's synthesised `Codable` handles it if the property is `Optional` or has a `decodeIfPresent` custom init — we use the latter for all non-optional additions).

## 3.5 Account layer — decision and justification

**Decision: Sign in with Apple as the only sign-in, a local `UserProfile` in Application Support, the credential state in the Keychain, and CloudKit private database for optional cross-device sync. Plus one ~80-line Cloudflare Worker as the OpenAI proxy. No Supabase, no Firebase, no custom user database.**

**Justification.**

1. **Zero backend for identity.** Apple's `ASAuthorizationAppleIDProvider` gives a stable, opaque `user` string, a relayed email, and an optional name — that *is* the account. There is no password, no reset flow, no email verification, no PII at rest on our side, and no GDPR data-subject surface to build.
2. **App Store policy alignment.** If we offered any third-party sign-in we would be *required* to offer Sign in with Apple anyway (App Review Guideline 4.8). Offering only Sign in with Apple is always compliant and is the minimum-surface choice.
3. **Sync for free.** The room library is per-user, private, and never shared. CloudKit's private database with a single custom zone gives multi-device sync, conflict resolution by `updatedAt`, and server-side storage quota against the *user's* iCloud, at zero infrastructure cost and zero DevOps. Supabase would mean provisioning a project, a Postgres schema, RLS policies, storage buckets for USDZ blobs, a JWT bridge from Apple's identity token, and an ongoing bill — for capabilities CloudKit already gives us.
4. **Offline-first is preserved.** Sign-in is skippable (`UserProfile.Kind.anonymous`). Everything works signed-out; signing in later adopts the existing local library into CloudKit.
5. **The one thing that genuinely needs a server** is the OpenAI key, which research §8.1 says must not be in the bundle. That is one stateless function, not a platform:

```
ledge-ai-proxy (Cloudflare Worker, 1 file, `wrangler deploy`)
  POST /v1/object-properties
  Authorization: Bearer <Apple identity token (JWT)>
  → verifies the JWT against https://appleid.apple.com/auth/keys (cached 24 h),
    checks `aud == ai.skarmy.Ledge` and `exp`,
    rate-limits per `sub` (60 req / 5 min) via a Durable Object counter,
    forwards the body to https://api.openai.com/v1/responses with the org key
    from a Worker secret, streams the response back verbatim.
  No storage. No logs of request bodies. No user table.
```
   Anonymous users get an install-scoped token minted by the Worker on first launch (a signed opaque string in the Keychain) with a lower rate limit. In `DEBUG`, `ObjectLLMClient` reads `.secrets/openai_key` directly and calls OpenAI, so engineers can work without the Worker deployed — gated by `#if DEBUG` and a `FeatureFlags.directOpenAI` flag that is `false` in Release by compile-time constant, not configuration.

```swift
// Core/Account/AccountService.swift
public protocol AccountServicing: Sendable {
    var profile: UserProfile? { get async }
    func restore() async -> UserProfile?
    func signInWithApple(_ credential: AppleCredential) async throws -> UserProfile
    func continueAnonymously() async throws -> UserProfile
    func signOut() async throws
    func deleteAccountAndAllData() async throws
    /// Bearer token for the AI proxy; refreshes silently.
    func serviceToken() async throws -> String
    func update(_ mutate: @Sendable (inout UserProfile) -> Void) async throws
}

public struct AppleCredential: Sendable {
    public let userIdentifier: String
    public let identityToken: Data
    public let fullName: PersonNameComponents?
    public let email: String?
}

public protocol KeychainClient: Sendable {
    func get(_ key: String) throws -> Data?
    func set(_ data: Data, for key: String) throws
    func delete(_ key: String) throws
}
```

**Credential revocation.** `ASAuthorizationAppleIDProvider.getCredentialState(forUserID:)` is checked on every foreground; `.revoked`/`.notFound` downgrades to anonymous and shows a non-blocking toast. `ASAuthorizationAppleIDProvider.credentialRevokedNotification` is observed.

## 3.6 Dependency injection

**Decision: a single `LedgeEnvironment` struct of protocol-typed, `Sendable` services, injected through the SwiftUI environment, constructed once by `CompositionRoot`.** No third-party DI container, no singletons, no `@EnvironmentObject` graph.

```swift
// App/LedgeEnvironment.swift
public struct LedgeEnvironment: Sendable {
    public var rooms:        any RoomStoring
    public var account:      any AccountServicing
    public var settings:     any SettingsStoring
    public var scannerFactory: @Sendable @MainActor () -> any RoomScanning
    public var understanding: any ObjectUnderstanding
    public var verdicts:     any VerdictEngine
    public var stageFactory: @Sendable @MainActor () -> any Stage3D
    public var risk:         any RiskScoring
    public var mitigations:  any MitigationCataloging
    public var records:      any RecordLibrary
    public var telemetry:    any TelemetryRecording
    public var clock:        any ClockProviding
    public var flags:        FeatureFlags

    public static let preview = LedgeEnvironment(/* all fakes, deterministic */)
}

private struct LedgeEnvironmentKey: EnvironmentKey {
    static let defaultValue = LedgeEnvironment.preview
}
public extension EnvironmentValues {
    var ledge: LedgeEnvironment {
        get { self[LedgeEnvironmentKey.self] } set { self[LedgeEnvironmentKey.self] = newValue }
    }
}
```

```swift
// App/CompositionRoot.swift
@MainActor
public enum CompositionRoot {
    public static func live() -> LedgeEnvironment { … }
}

// App/LedgeApp.swift
@main struct LedgeApp: App {
    @State private var env = CompositionRoot.live()
    @State private var router = AppRouter()
    var body: some Scene {
        WindowGroup { RootView().environment(\.ledge, env).environment(router) }
    }
}
```

**Rules that make this testable:**

1. Every service is a **protocol** in `Core/`, with a `Live*` implementation and a `Fake*` implementation in `Tests/`. The protocol is `Sendable`; implementations are `actor`s or immutable `struct`s, except the two `@MainActor` ones (`RoomScanning`, `Stage3D`) which wrap main-actor-bound Apple classes and are therefore vended by **factory closures**, not stored instances — a `@MainActor` value cannot live in a `Sendable` struct.
2. **View models are `@Observable` classes that take `LedgeEnvironment` in `init`.** They never reach for a singleton and never construct a service. A view model test is `let m = ResultsModel(env: .test(rooms: fakeStore))`.
3. **`Core/` never imports SwiftUI**, so every algorithm is testable without a host app. `Core/Stage3D/` is the single exception that imports RealityKit, and is the only part of `Core/` that is not pure.
4. **Time and randomness are injected.** `ClockProviding` supplies `now`; every stochastic path takes an explicit `UInt64` seed (`SeededGenerator`, already implemented). There is no call to `Date()` or `SystemRandomNumberGenerator` anywhere in `Core/`.
5. **Network is injected.** `NetworkClient` is a protocol with one method `func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)`; the fake replays recorded fixtures, including the adversarial ones (§7.3).

```swift
public protocol ClockProviding: Sendable { var now: Date { get } }
public protocol NetworkClient: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}
public struct FeatureFlags: Sendable, Equatable {
    public var directOpenAI: Bool            // DEBUG only
    public var stageReconciliation: Bool     // default true
    public var ensembleSize: Int             // override for tests
    public var showPhysicsDebugOverlay: Bool
}
```

## 3.7 Concurrency model

- **Swift 6, `SWIFT_STRICT_CONCURRENCY: complete`.** No `@unchecked Sendable` outside two audited places: `ScanFramePump.Snapshot` (holds a deep-copied `CVPixelBuffer`, documented) and `InMemoryFileSystemClient` (test-only, lock-guarded).
- `RoomStore` is an `actor`. `AnalyticVerdictEngine` and `EnsembleRunner` are `struct`s with pure `nonisolated` functions run on `Task.detached(priority: .userInitiated)` inside a `TaskGroup`.
- `RoomCaptureSession`, `RoomBuilder`, `RoomCaptureView`, `ARView`, `Entity` and `ShapeResource` are all main-actor-bound and **not `Sendable`**. Therefore `RoomScanning` and `Stage3D` are `@MainActor` protocols (RoomPlan research §7.4 documents the exact Swift 6 conformance error if they are not).
- RoomPlan delegate callbacks arrive `nonisolated`; every implementation hops with `Task { @MainActor in … }`.
- **Every `switch` over a RoomPlan or Vision enum has `@unknown default`.** This is a hard error in Swift 6 under library evolution, not a warning (RoomPlan research §1.3).

---

# 4. The physics engine

## 4.0 The two-track architecture in one picture

```
                    ┌──────────────────────────────────┐
                    │      SimulationScenario           │   ONE Codable value.
                    │  • GroundMotionDescriptor         │   Pure data. Deterministic.
                    │  • floor amplification H_f        │   Hashable → cacheable.
                    │  • [BodySpec] (mass, b, h_cm, μ,  │
                    │     r, size, transform, support)  │
                    └───────────┬──────────┬────────────┘
                                │          │
            ┌───────────────────┘          └───────────────────┐
            ▼                                                   ▼
┌───────────────────────────┐                    ┌──────────────────────────────┐
│  TRACK A — ANALYTIC        │                    │  TRACK B — REALITYKIT        │
│  AnalyticVerdictEngine     │                    │  RealityStage                │
│  Ishiyama state machine    │                    │  d'Alembert base excitation  │
│  + Housner ODE + Newmark   │                    │  60 Hz, 16/8 solver iters    │
│  RK4, dt = 0.005 s, N = 24 │                    │  1× real time, ≤150 bodies   │
│  headless, deterministic   │                    │  visual only                 │
│  ~40 ms for a 12-obj room  │                    │                              │
└─────────────┬─────────────┘                    └──────────────┬───────────────┘
              │                                                  │
              │  [ObjectOutcome] + DisplayContract               │
              │  ★ THE VERDICT ★                                 │
              ├─────────────────────────────────────────────────►│
              │            contracts are INPUTS to Track B        │
              ▼                                                  ▼
     Report (S-15, S-16)                              OutcomeReconciler
     Risk scores, advice                        (bounded corrective control)
                                                            │
                                                            ▼
                                                   What the user watches (S-14)
```

**The invariant, stated once and enforced by test:** *every number the user reads and every verdict word ("topples", "slides", "stays put") originates in Track A. Track B never produces a fact. Track B is constrained by Track A's `DisplayContract` so that what is seen matches what is read.*

## 4.1 Base excitation — the chosen method

**d'Alembert inertial forces.** Floor and walls are `.static` and never move. Every dynamic body receives `F_i = −m_i · a_g(t)` once per **physics** step, applied in a `PhysicsSimulationEvents.WillSimulate` handler. The vertical component is folded into `PhysicsSimulationComponent.gravity` as `[0, −(9.80665 + a_v(t)), 0]` rather than being added as a force — that is exact and free.

This is not an approximation. In the ground-fixed non-inertial frame, which translates without rotating, there are no Coriolis or centrifugal terms, so the equations of motion are *identical* to the moving-floor formulation. The research measured both: a 2 Hz / 0.5 g sine on a 0.3 × 1.8 × 0.4 m 60 kg block at μ = 0.4 gave −0.0888 m sliding with a kinematic floor and −0.0826 m with inertial forces — agreement to 7 % with none of the bookkeeping.

Three consequences we exploit:
- Every measured quantity (sliding distance, tip angle, drop height) is **already relative to the ground**. No frame subtraction anywhere.
- All boundary geometry is `.static` → infinite mass, zero velocity, perfect contact manifolds.
- The same `a_g(t)` array drives Track A and Track B. There is exactly one accelerogram.

**Forbidden:** applying forces from `SceneEvents.Update`. Measured, that fires at *display* rate and applied **2.017× the intended force** on a 120 Hz panel — silently correct on 60 Hz devices and silently wrong on every ProMotion iPhone. A unit test asserts the subscription is to `WillSimulate` (§7.2).

**Also forbidden:** rotating or scaling gravity to fake horizontal excitation. A 0.5 g horizontal tilt would reduce the vertical load by 11 %.

```swift
// Core/Stage3D/BaseExcitationDriver.swift
@MainActor
public final class BaseExcitationDriver {
    public init(simulationRoot: Entity, motion: GroundMotion, gravity: Double = Physics.g)
    /// Subscribes to PhysicsSimulationEvents.WillSimulate on `simulationRoot`.
    public func attach(to scene: RealityKit.Scene)
    public func detach()
    public func rebuildBodyCache()
    public private(set) var time: Double        // advanced by deltaTime, not wall clock
    public private(set) var stepCount: Int
    public var isFinished: Bool { time >= motion.duration }
}
```

Body-cache rule: masses and entity references are snapshotted once so the hot loop performs zero component lookups. `deltaTime` was **16 667 µs on every sample** across every probe — the step is a hard 1/60 s and there is no API to change it.

## 4.2 Ground motion generation

### 4.2.1 The pipeline

```
user input  ─┬─ intensity (MMI)  ──► Worden 2012 inverse ──► PGA_target, PGV_target
             └─ (M, R)           ──► Joyner–Boore 1981 + site factor ──► PGA_target
                                     └─► Worden 2012 forward ──► MMI (shown back to the user)
PGA_target, soil, M ──► AccelerogramSynthesizer ──► a_g(t)   [ground surface, 200 Hz]
a_g(t) ──► FloorAmplification(H_f, T_a, ζ=0.05) ──► a_f(t)   [the floor the room is on]
a_f(t) ──► per-object support amplification ──► a_obj(t)     [shelf/countertop objects]
```

### 4.2.2 MMI ↔ PGA/PGV — Worden et al. (2012), `wgrw12`

Already implemented in `Core/Seismic/IntensityScale.swift`; the spec pins the coefficients.

Piecewise-linear, `Y` = PGA in cm/s² or PGV in cm/s:

```
log10 Y ≤ T1'        MMI = C1' + C2'·log10 Y
T1' < log10 Y ≤ T1   MMI = C1  + C2 ·log10 Y
log10 Y > T1         MMI = C3  + C4 ·log10 Y
```

| IMT | C1 | C2 | C3 | C4 | T1 | T2 | C1' | C2' | T1' | T2' |
|---|---|---|---|---|---|---|---|---|---|---|
| PGA | 1.78 | 1.55 | −1.60 | 3.70 | 1.57 | 4.22 | 1.71 | 2.08 | 0.14 | 2.0 |
| PGV | 3.78 | 1.47 | 2.89 | 3.16 | 0.53 | 4.56 | 4.62 | 2.17 | −1.21 | 2.0 |

Inverse selects on MMI vs `T2`/`T2'`. **Rule: use PGA below MMI VII and PGV above** (Wald's own ShakeMap recommendation), because low intensities are driven by what people feel and high intensities by damage.

The UI presets are the ShakeMap instrumental-intensity bin edges verbatim (%g): `0.17 / 1.4 / 3.9 / 9.2 / 18 / 34 / 65 / 124`, with midpoints `0.001 / 0.005 / 0.025 / 0.062 / 0.13 / 0.25 / 0.47 / 0.90 / 1.5` g for MMI I–X+.

### 4.2.3 (M, R) → PGA — Joyner & Boore (1981)

```
R = sqrt(d_jb² + 7.3²)                                    [km]
log10 PGA(g) = −1.02 + 0.249·M − log10 R − 0.00255·R      σ = 0.26
log10 PGV(cm/s) = −0.67 + 0.489·M − log10 R' − 0.00256·R', R' = sqrt(d_jb² + 4.0²)
```

Site amplification via the NEHRP `Fa` table (A 0.8 / B 0.9 / C 1.2 / D 1.6 at low S_S / E 2.4), or the continuous BSSA14 linear site term `ln(amp) = −0.60·ln(Vs30/760)` with Vs30 floored at 150 m/s. We use the continuous form (`IntensityScale.vs30(for:)` exists).

Validation checkpoint hard-coded as a test: **M 7.0 at d_jb = 15 km → PGA = 0.287 g → MMI 7.5.**

### 4.2.4 Synthetic accelerograms — the default

`AccelerogramSynthesizer` (exists) implements:

1. **Clough–Penzien PSD** (never bare Kanai–Tajimi — `S_KT(0) = S0 ≠ 0` makes velocity and displacement diverge):

```
             1 + 4ζg²(ω/ωg)²                (ω/ωf)⁴
S(ω) = S0 · ───────────────────── · ─────────────────────────
          [1−(ω/ωg)²]² + 4ζg²(ω/ωg)²   [1−(ω/ωf)²]² + 4ζf²(ω/ωf)²
```

with Der Kiureghian & Neuenhofer (1992) Table 1 parameters, `ω_f = 0.1 ω_g`, `ζ_f = 0.6`:

| Soil | ω_g (rad/s) | ζ_g | ω_f | ζ_f | T_g (s) |
|---|---|---|---|---|---|
| Firm / rock (B–C) | 15.0 | 0.60 | 1.50 | 0.60 | 0.42 |
| Medium / stiff (C–D) | 10.0 | 0.40 | 1.00 | 0.60 | 0.63 |
| Soft (D–E) | 5.0 | 0.20 | 0.50 | 0.60 | 1.26 |

2. **Spectral realisation** (Shinozuka & Deodatis 1991) by **inverse FFT**, not a double loop: `A_k = √(2·S(ω_k)·Δω)·N·e^{iφ_k}`, Hermitian-symmetric, `φ_k ~ U(0, 2π)` from `SeededGenerator`. `f_max = 25 Hz`, `N ≥ 2048`, `Δt = 0.005 s`.

3. **Jennings–Housner–Tsai envelope**: `e(t) = (t/t1)²` rising, `1` on the plateau, `exp[−c(t−t2)]` decaying, with the magnitude-keyed table (t1, plateau D, c): M5.0 (1.0, 3.0, 0.60) · M5.5 (1.5, 5.0, 0.45) · M6.0 (2.0, 7.5, 0.35) · M6.5 (2.5, 10.0, 0.28) · M7.0 (3.0, 13.5, 0.22) · M7.5 (4.0, 18.0, 0.18) · M8.0 (5.0, 25.0, 0.14). Plateau × 1.3 for soft soil; +0.06 s per km of distance.

4. **Baseline correction**: 4th-order zero-phase Butterworth high-pass at 0.10 Hz (M ≥ 6.5) or 0.25 Hz (M < 6.0); remove the acceleration mean; integrate to velocity, remove a linear trend, differentiate back. **Without this the block "slides" from a numerical artefact.**

5. **Scale to target PGA**: `a_final = a · PGA_target / max|a|`.

6. **Verify**: recompute PGV and assert it is within a factor 2 of the Worden-inverse PGV for the target MMI. If not, the synthesiser adjusts `ω_g` (lower `ω_g` → more velocity), never the amplitude. This check runs in Release too and logs a telemetry counter if it trips.

7. **Vertical component**: independent phase seed (`seed &+ 0x5EED_1D11`), `ω_g × 1.5` (vertical motion is richer in high frequency), amplitude `0.65 × a_h` peak. Vertical matters because it modulates the friction normal force, `F_f = μ·m·(g + a_v)`, and `a_v < −g` sends the object ballistic.

### 4.2.5 Real records

Three recorded motions ship, resampled to Δt = 0.005 s and stored as `Resources/Data/records/*.json` (`{dt, name, event, station, pga_g, pgv_cms, ax:[…], ay:[…]}`).

| Record | Source | Licence | PGA | PGV | Note |
|---|---|---|---|---|---|
| El Centro 1940, Array 9, 180° | CESMD / COSMOS VDC | US Federal, public domain (17 U.S.C. §105) | 0.319 g | 33.4 cm/s | The golden validation record |
| Northridge 1994, Sylmar Olive View 360 | CESMD | US Federal, public domain | 0.843 g | 129.4 cm/s | Near-fault fling; overturns things El Centro doesn't |
| Kobe 1995 JMA 000 | ESM (ORFEUS/INGV) | **CC BY 4.0** — attributed in Settings → Licences | 0.821 g | 81.3 cm/s | |

**PEER NGA-West2 `.AT2` files are never bundled** — their terms forbid redistribution. K-NET/KiK-net likewise.

When a real record is chosen, it is **scaled to the target PGA** by a scalar and the scale factor is shown in the Advanced panel ("El Centro × 1.72"). Scale factors above 3.0 are refused with a note steering the user to synthetic — beyond that the record's frequency content is no longer credible at that amplitude.

## 4.3 Floor amplification

**Chosen model: ASCE 7-22 §13.3.1 `H_f`, un-reduced.** ASCE 7-16's `(1 + 2z/h)` is implemented as a cross-check and shown in the method screen, but `H_f` is what drives the simulation, because it correctly captures that **stiff low-rise buildings whip harder at the roof than tall flexible ones** — which is precisely the residential case Ledge lives in.

```
T_a  = C_t · h_n^x                     ASCE 7-16 Eq. 12.8-7
a1   = min(1 / T_a, 2.5)
a2   = max(1 − (0.4/T_a)², 0)
H_f  = 1 + a1·(z/h) + a2·(z/h)^10
PFA  = PGA · H_f
```

with `C_t = 0.0488, x = 0.75` for wood frame / masonry / "all other", `C_t = 0.0724, x = 0.80` for steel moment frame.

**⚠️ Never divide by `R_p`.** `R_p` is a design ductility allowance, not physics; dividing would under-predict real motion by 1.5–6×. A unit test asserts `R_p` appears nowhere in the simulation path (it appears only in §6's anchorage-sizing helper).

Worked, and asserted in tests: 1-storey wood house, `h_n = 3 m` → `T_a = 0.111 s`, `a1 = 2.5` (capped), `a2 = 0` → at `z/h = 1`, `H_f = 3.5`. A 20-storey steel building, `h_n = 60 m` → `T_a = 1.90 s`, `a1 = 0.53`, `a2 = 0.96` → `H_f = 2.49` at the roof. Ground floor is always `H_f = 1.0`.

**Floor time history.** The object does not see a scaled copy of the ground motion — it sees a *filtered* one. We cascade a SDOF floor filter at `T_f = T_a`, `ζ_f = 0.05`:

```
ẍ + 2ζ_f ω_f ẋ + ω_f² x = −ü_g(t)
a_floor(t) = ü_g(t) + ẍ(t)                      [absolute acceleration]
then rescale so max|a_floor| = PGA · H_f        [ties amplitude back to ASCE]
```

Integrated with the same RK4 stepper at Δt = 0.005 s. This is what makes "everything came off the second-floor bookshelf" fall out of the model rather than being asserted.

**Per-object support amplification** for shelf/countertop objects:

```
a_object(t) = a_floor(t) · A_furn · A_shelf
A_furn  = 1.0  anchored/rigid
        | 1.3  unanchored squat host
        | 1.8  tall unanchored host, at its top
A_shelf = 1.0 + 1.2 · (z_support / H_host)      →  1.0 at floor, 2.2 at the top shelf
```

So an object on the top shelf of a tall unanchored bookcase sees ~3–4× the floor PGA. `A_furn` is chosen from the *host* object's own profile, resolved through `parentSourceIdentifier` or, failing that, by geometric containment.

```swift
// Core/Seismic/FloorAmplification.swift
public struct FloorAmplification: Sendable {
    public static func fundamentalPeriod(_ ctx: BuildingContext) -> Double
    public static func hF(_ ctx: BuildingContext) -> Double
    public static func asce716Factor(_ ctx: BuildingContext) -> Double   // 1 + 2z/h, cross-check
    /// SDOF cascade + rescale to PGA·H_f. Pure, deterministic.
    public static func floorMotion(ground: GroundMotion, context: BuildingContext) -> GroundMotion
    public static func supportAmplification(host: ScannedObject?, supportHeightM: Double) -> Double
}
```

## 4.4 Mass estimation pipeline

Summarised here; specified in full in §5.

```
V_bbox = dx · dy · dz                              from LiDAR, authoritative
archetype ← geometry heuristics ∪ Vision labels ∪ LLM type      (§5.2, §5.4, §5.5)
m_prior = clamp(ρ_eff(archetype) · V_bbox, m_min(archetype), m_max(archetype))
m_final = inverseVarianceBlend(m_prior, m_llm)  with hard clamp and weight cap   (§5.6)
h_cm    = f_cm(archetype) · H,  LLM may move it by at most ±0.15                 (§5.6)
```

Two archetypes bypass the volume model because it fails on them:
- **Flat-panel TV**: `m = 11·(W·H) + 2` kg from screen *area*. A 1.10 × 0.65 m panel → ~10 kg, verified against real 50″ sets.
- **Fixed-mass items** (toilet 35–55 kg, acrylic bath 25–40 kg, cast-iron bath 100–160 kg): a fixed range, no volume term.

**Stacking.** When object B's base sits within 5 cm of object A's top and B's footprint is contained in A's, we compute a combined block for A: `h_cm' = (m_A·h_cmA + m_B·h_B)/(m_A + m_B)`, `b` unchanged. A 16 kg TV on a 95 kg dresser moves `h/b` from 1.64 to 1.95. B is *also* simulated separately, on a base excitation equal to A's top-surface motion.

**Water heaters** get a hard rule: if `archetype == .waterHeater`, mass is the **full** figure (40 gal → 206 kg, 50 gal → 250 kg). An empty water heater is not a scenario that exists in a house.

## 4.5 Friction assignment

Each object gets a `(μ_s, μ_k, η)` triple from a **footing × floor-finish** lookup, keyed by archetype (which determines the footing material) and `BuildingContext.floorFinish`. Values from Marks' Handbook, Engineering ToolBox, and Chaudhuri & Hutchinson (2005) — the last being directly measured for seismic sliding of building contents.

| Footing (from archetype) | carpet | hardwood | tile | vinyl/laminate | concrete |
|---|---|---|---|---|---|
| wood/particleboard | 0.70 | 0.35 | 0.35 | 0.33 | 0.42 |
| rubber foot (washer, some appliances) | 0.80 | 0.85 | 0.75 | 0.60 | 0.75 |
| steel/plastic appliance foot | 0.65 | 0.32 | 0.40 | 0.35 | 0.45 |
| felt glide | 0.55 | **0.22** | 0.25 | 0.22 | 0.30 |
| PTFE/nylon glide | 0.45 | **0.14** | 0.16 | 0.14 | 0.20 |
| castors, unlocked | **0.02** | 0.02 | 0.02 | 0.02 | 0.02 |
| ceramic/glass (on a shelf, not the floor) | — | 0.28 | 0.38 | 0.30 | — |
| paper/cardboard (books on a shelf) | — | 0.38 | 0.38 | 0.38 | — |

Rules:
- `μ_k = 0.85 · μ_s` unless a measured pair exists.
- Ensemble sampling applies a **lognormal ±25 %** to μ. Friction is the single largest source of variance because the slide-vs-rock branch `μ_s ≶ tan α` is a hard switch.
- Vertical acceleration modulates capacity every step: `F_f = μ·m·(g + a_v)`. With V/H = 0.65 the instantaneous capacity swings ±65 %, so sliding starts earlier than `μ_s g` suggests.
- **Anti-mitigation flag:** felt and PTFE glides *reduce* μ below most tip thresholds. When detected (or when the archetype defaults to them) the report says so explicitly — this is a finding, not a footnote.
- **Museum putty** (a mitigation, not a default) is modelled as `μ_eff = 3.0` for objects ≤ 5 kg and is refused above that.

Restitution material factor η (Housner `r = η·(1 − 1.5 sin²α)`): hard/hard 0.95, wood-on-wood/tile 0.90, wood/plastic on vinyl 0.85, **carpet 0.65**, rubber feet 0.70.

## 4.6 Track A — the analytic verdict engine

**This is the ground truth. It produces the risk verdict. It is pure, deterministic, headless, and 100 % unit-tested.**

### 4.6.1 Model per object

Ishiyama's (1982) six-mode state machine; v1 implements modes 0/1/2/6 fully and escalates 3/4/5 (logged, and mode 3 approximated as whichever of slide/rock has the larger driving margin).

```
0 REST · 1 SLIDE · 2 ROCK · 3 SLIDE-ROCK · 4 FREE-FLIGHT · 5 ROCK-JUMP · 6 OVERTURNED
```

State: `[x, ẋ, θ, θ̇, pivot ∈ {−1,0,+1}]`. Δt = 0.005 s with 8 substeps → **1600 Hz effective**, RK4, with **bisection event detection** to 1e-7 s on every ẋ zero-crossing and every θ zero-crossing.

**Geometry** (using the true centre of mass, not the centroid):

```
b     = half of the smaller horizontal dimension (the tipping direction)
h_cm  = comHeightFraction · H
α     = atan(b / h_cm)                    critical tilt
R     = √(b² + h_cm²)
I_O   = I_cm + m·R²,  I_cm = (m/3)(b² + h_cm²) for a uniform box  →  I_O = (4/3)mR²
p     = √(m g R / I_O) = √(3g / 4R)       frequency parameter
```

**Initiation** (`n = 1 + a_v/g` the normal-force modulation):

```
sliding starts when  |a| > μ_s · g · n
rocking starts when  |a| > g · n · tan α
μ_s < tan α → pure sliding | μ_s > tan α → pure rocking | μ_s ≈ tan α → slide-rock
```

**Sliding** (Newmark 1965):

```
STUCK   while |ü_g| ≤ μ_s(g + v̈_g)
SLIDING ẍ = −ü_g(t) − μ_k(g + v̈_g)·sign(ẋ)
→ STUCK on ẋ zero-crossing when |ü_g| ≤ μ_s(g + v̈_g)
```

**Rocking** (Housner 1963, exact, no small-angle assumption):

```
θ̈ = −p² [ (1 + v̈_g/g)·sin(α·sgn θ − θ) + (ü_g/g)·cos(α·sgn θ − θ) ]
```

**Impact** at θ = 0: `θ̇⁺ = r · θ̇⁻`, pivot flips, impact counted.
`r = η · (1 − 1.5 sin²α)`, valid for α ≤ 54.7°; above that the block is too squat and we force the sliding branch.

**Overturning**: `|θ| ≥ α` **and** `θ̇·sgn(θ) > 0`. The second condition is not optional — a block can reach θ = α with θ̇ < 0 and fall *back*. That near-miss case is exactly what a naive implementation gets wrong.

**Free rocking period** (used as a test oracle): `T_rock = (4/p)·cosh⁻¹[1/(1 − θ₀/α)]` → ∞ as θ₀ → α. The block *softens* with amplitude; it has no natural frequency. This is why overturning is a **pulse-energy** problem, not a spectral-acceleration one, and why near-fault records topple things El Centro leaves standing at similar PGA.

**Velocity criterion** (Ishiyama 1982), the essential second half:

```
Δv_min = (1/cos α)·√[ 8gR(1 − cos α) / 3 ]        ≈ 1.155·b·√(g/h_cm) for small α
```

**Combined screen** (used for the fast preview path and for the S-13 live readout, never for the final verdict):

```
overturning requires BOTH  a_floor > g·tan α  AND  PGV_floor > k·Δv_min,  k = 1.6
```

**Wall-mounted objects** do not use the block model at all. They fail by fastener pull-out or hook disengagement:

```
F_demand = m · a_component            (a_p = 1.0 for rigid mounts)
F_capacity:  open picture hook   → fails at ANY out-of-plane swing (treated as 0.05 kN)
             drywall toggle 1/8" → 0.20–0.35 kN shear
             #8 × 2.5" into stud → 0.9–1.4 kN withdrawal
             1/4" × 3" lag       → 2.7–4.0 kN
ratio = F_demand / F_capacity ;  > 1.0 → falls
```
Mount type is unknown, so we assume the **worst plausible** for the archetype (a framed picture assumes an open hook; a wall TV assumes a drywall anchor unless the user says otherwise) and say so in the report. This is the conservative direction, and it matches reality: the dominant failure is hook *geometry*, not anchor strength.

**Leaning mirrors** are a hard-coded special case: not a block, a two-point-supported plank in unstable equilibrium. `slides out and falls if a_floor > 0.6·μ_s·g`, and the score is **floored at High** regardless (documented injury source: large glass, head height, bedrooms).

**Shelf/counter objects** run the same solver on `a_object(t)` (§4.3) with the additional criterion `slide_net > distanceToSupportEdgeM` → `.fellOffSupport`, and consequence energy `E = m·g·(z_support + h_cm)`.

### 4.6.2 The ensemble

**A single deterministic run is not a meaningful answer.** The overturning boundary in the `(ω_p/p, a_p/(g tan α))` plane is non-monotonic with a fractal edge — there are "safe islands" where a *larger* pulse does *not* overturn a block. So we run **N = 24** realisations and report probabilities.

Per realisation `i ∈ [0, N)`, derived deterministically from `config.seed`:

| Perturbation | Distribution |
|---|---|
| Accelerogram phase | `seed &+ UInt64(i) &* 0x9E3779B97F4A7C15` |
| μ_s, μ_k | lognormal, median = table, σ_ln = 0.22 (≈ ±25 %) |
| mass | lognormal, median = `massKg`, σ_ln from `(massHigh − massLow)/4` |
| h_cm | normal, σ = 0.05·h_cm |
| b | normal, σ = 0.03·b |
| η | uniform ±0.05 |

Realisation 0 is always the **unperturbed** run, and it is the one Track B displays. Outputs:

```
P_OT    = fraction reaching OVERTURNED
P_FALL  = fraction with slide_net > edge_distance
P_SLIDE = fraction with slide_net > 0.15 m
P_ANCH  = 1 if demand/capacity > 1 else demand/capacity        (wall-mounted)
L       = max(P_OT, P_FALL, P_ANCH, 0.5·P_SLIDE)
```

Medians (not means) of `tip_ratio`, `slide_net`, `slide_path`, `impact_energy`, `t_failure` are reported.

**Performance budget:** a 12-object room × 24 realisations × 40 s at 1600 Hz = 12 × 24 × 64 000 RK4 steps ≈ 18 M steps. Measured target: **< 400 ms** on an A17 across a `TaskGroup` of 6 concurrent tasks. If a room exceeds 2 s, the ensemble degrades to N = 12 and the report says "12 simulated motions" — the count is always shown, never hidden.

```swift
// Core/Physics/AnalyticVerdictEngine.swift
public protocol VerdictEngine: Sendable {
    func run(scenario: SimulationScenario) async -> SimulationResult
    /// Single unperturbed realisation. Used for S-13's live readout and by Track B.
    func preview(scenario: SimulationScenario) -> [ObjectID: RigidBlockSolver.Result]
    /// Re-run one object with a mitigation applied, for the "After this fix" number.
    func rescore(objectID: ObjectID, applying: MitigationEffect,
                 in scenario: SimulationScenario) async -> ObjectOutcome
}

public struct AnalyticVerdictEngine: VerdictEngine {
    public init(risk: any RiskScoring, ensemble: EnsembleRunner = .init())
}
```

### 4.6.3 `SimulationScenario` — the single shared description

```swift
public struct SimulationScenario: Codable, Sendable, Equatable, Hashable {
    public var runID: RunID
    public var roomID: RoomID
    public var config: SimulationConfig
    public var building: BuildingContext
    public var motion: GroundMotionDescriptor
    public var bodies: [BodySpec]
    public var geometry: RoomGeometrySnapshot

    /// Deterministic content hash. Two equal scenarios MUST produce identical
    /// results in both tracks. Used as the results cache key and asserted in tests.
    public var contentHash: UInt64 { … }
}

public struct BodySpec: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: ObjectID
    public var displayName: String

    // --- shared by both tracks; the ONLY source of these numbers ---
    public var sizeM: SIMD3<Float>              // full extents
    public var transform: simd_float4x4         // centred, world
    public var massKg: Double
    public var comHeightFraction: Double
    public var staticFriction: Double
    public var kineticFriction: Double
    public var restitutionFactor: Double        // η
    public var mounting: Mounting
    public var isAnchored: Bool
    public var supportHeightM: Double
    public var distanceToSupportEdgeM: Double?
    public var supportAmplification: Double     // A_furn · A_shelf
    public var hostID: ObjectID?

    // --- Track A geometry, derived once so both tracks agree exactly ---
    public var halfWidthM: Double { Double(min(sizeM.x, sizeM.z)) / 2 }
    public var comHeightM: Double { Double(sizeM.y) * comHeightFraction }
    public var alpha: Double { atan(halfWidthM / comHeightM) }
    public var pivotRadiusM: Double { (halfWidthM*halfWidthM + comHeightM*comHeightM).squareRoot() }
    public var frequencyParameter: Double { (3 * Physics.g / (4 * pivotRadiusM)).squareRoot() }
    public var rockingThresholdG: Double { halfWidthM / comHeightM }
    public var slidingThresholdG: Double { staticFriction }

    // --- Track B only ---
    public var isDynamicInStage: Bool           // false for built-ins, walls, anchored fixtures
    public var visualArchetype: Archetype
    public var inertiaKgM2: SIMD3<Float>        // exact box inertia at the specified COM
}
```

`BodySpec` is `Hashable` and `contentHash` is a stable FNV-1a over its canonical encoding. **Both tracks read the same `BodySpec`.** There is no second place where a mass or a friction coefficient is written.

## 4.7 Track B — the RealityKit stage, and how the two are kept consistent

### 4.7.1 Scene construction

- One `Entity` simulation root with `PhysicsSimulationComponent`: `gravity = [0, −9.80665, 0]`, `solverIterations = (positionIterations: 16, velocityIterations: 8)`.
- Floor and every wall: `.static`, `generateBox` colliders, `PhysicsMaterialResource.generate(staticFriction:dynamicFriction:restitution:)` from the room's floor finish.
- Each dynamic body: `ModelEntity`, `CollisionComponent(shapes: [generateBox(size:)])`, `PhysicsBodyComponent(massProperties:material:mode:.dynamic)` with `PhysicsMassProperties` built from `BodySpec.massKg` and `BodySpec.inertiaKgM2`, `centerOfMass.position = [0, sizeM.y·(comHeightFraction − 0.5), 0]`, plus `PhysicsMotionComponent()`.
- **`linearDamping = 0` and `angularDamping = 0` on every body.** The defaults are non-zero and bleed energy, which would make sliding distances systematically short.
- `isContinuousCollisionDetectionEnabled = false` for furniture (a 1 m/s wardrobe moves 1.7 cm per step — no tunnelling risk), `true` for debris < 0.15 m.
- Collision box compounds only where a single box is grossly wrong (L-shaped sofa via `SofaType.lShaped` → two boxes with `offsetBy(translation:)`).

**Hard design constraints from measurement:**
- **No dimension below 2 cm.** There is a ~0.5 mm contact margin; a 1 mm cube floats a full edge length above the floor. Objects smaller than 2 cm are merged into their host body and are not separate physics bodies.
- **Dynamic-on-dynamic mass ratio ≤ 100:1.** At 2500:1 with default iterations a heavy box sank 31.5 mm with 4.3 mm jitter; at `(4,2)` iterations 500 kg fell clean *through* a 0.2 kg box. Where a ratio > 100:1 is unavoidable (a vase on a piano), that stack is placed under its **own** `PhysicsSimulationComponent` subtree with `solverIterations = (255, 255)`, which measured −0.8 mm sink and zero jitter. Only that island pays the cost.
- **≤ 150 dynamic bodies** on device. Beyond that, small clutter becomes `.static` decoration.

### 4.7.2 The consistency problem, stated honestly

RealityKit is a game-physics engine: a fixed 60 Hz step, semi-implicit Euler, a projected-Gauss-Seidel-family solver, box-vs-plane manifolds with 4 contact points. Measurement confirms it reproduces **quasi-static overturning correctly** (0.3 × 1.8 m block, analytic `a_crit = 0.167 g`; no tip at 0.14 g, topples at 0.20 g — bracketing the analytic value to ~2 %). But the same measurement found that under **oscillatory** 2 Hz / 0.5 g excitation at μ = 0.4 the block **slid without rocking** (max tilt 0.02°). Engines of this family systematically **over-damp rocking** and therefore **under-predict overturning**.

So: RealityKit is trustworthy for *plausibility*, not for *verdicts*. We do not try to fix that by tuning. We constrain it.

### 4.7.3 The `DisplayContract`

Track A emits, per body, a contract that Track B must satisfy:

```swift
public struct DisplayContract: Codable, Sendable, Equatable {
    public enum Ending: String, Codable, Sendable {
        case stays          // must not translate > toleranceM or tilt > 5°
        case slides         // must translate to within ±35 % of targetSlideM, must not topple
        case rocks          // must visibly tilt ≥ 0.35·α at some point, must not topple
        case topples        // must reach ≥ 80° tilt, in the window [t*−0.5, t*+1.5] s
        case fallsOff       // must leave its support and land
        case detaches       // wall-mounted: must separate and fall
    }
    public var ending: Ending
    public var targetSlideM: Double
    public var targetTipRatio: Double
    public var expectedFailureTimeS: Double?     // t* from Track A
    public var toleranceM: Double                // 0.02 m for `.stays`
    /// Cap on any corrective effort, as a fraction of the body's own overturning
    /// moment m·g·b. Hard-limited to 0.35. Beyond this we would be animating, not
    /// simulating, and the run is flagged instead.
    public var maxAssistFraction: Double         // default 0.35
}
```

### 4.7.4 `OutcomeReconciler` — bounded corrective control

Runs in the same `WillSimulate` handler as `BaseExcitationDriver`, **after** the excitation forces, once per physics step.

For each dynamic body:

1. **Measure** current tilt `θ_rk` (from `orientation.act([0,1,0])`) and horizontal displacement `d_rk` relative to its start.
2. **Compare** to the contract's expected trajectory at the current sim time, interpolated from Track A's realisation-0 time history (which is stored at 100 Hz per body — 4 KB per body for a 40 s record, entirely affordable).
3. **Correct**, with a saturating proportional controller:

```
error_θ = θ_A(t) − θ_rk(t)
M_assist = clamp( k_θ · error_θ · I_O ,  ±maxAssistFraction · m·g·b )
apply addTorque(M_assist about the tipping axis)

error_d = d_A(t) − d_rk(t)
F_assist = clamp( k_d · error_d · m ,  ±maxAssistFraction · μ_s·m·g )
apply addForce(F_assist along the sliding axis)
```

with `k_θ = 12 s⁻²`, `k_d = 20 s⁻²` (tuned so the correction settles in ~0.3 s without visible snapping; both are constants in `StageCalibration` and are covered by a smoothness test).

4. **Contract violations** are recorded. If at the end of the run a contract is unsatisfied, `SimulationModel` sets `stageDivergence = true`, which (a) logs a telemetry counter, (b) shows a one-line `label2` note under the transport bar — *"Playback simplified"* — and (c) **changes nothing in the report**.

**Why this is legitimate.** The corrective effort is capped at 35 % of the body's own overturning moment. It cannot make a stable object fall or a falling object stand — those decisions are Track A's, made by the correct physics. It can only *time-align* and *complete* a motion that the correct physics says happens, compensating for the game engine's known over-damping of rocking. The controller is off entirely (`FeatureFlags.stageReconciliation = false`) in the physics-agreement tests of §7.2, so the raw agreement between engines is measured and regression-tested independently.

### 4.7.5 Pre-flight calibration

At app first-run (and after any OS update, keyed on `ProcessInfo.operatingSystemVersion`), `StageCalibration` runs a 4-second headless RealityKit probe: a canonical 0.3 × 1.8 × 0.4 m, 60 kg block released from `θ₀ = 0.5α` on a μ = 1.0 floor, measuring the free-rocking decay ratio. From it we derive RealityKit's **effective restitution** `r_eff` and store `rockingGain = r_analytic / r_eff`, which scales `k_θ`. Result is cached in `SettingsStore`. Cost: 4 s, once, during onboarding, hidden behind the S-02 carousel.

### 4.7.6 The five consistency guarantees

1. **One scenario.** Both tracks consume the same `SimulationScenario`. There is no second mass table, no second friction table, no second accelerogram. Asserted by a test that mutates a `BodySpec` field and requires *both* tracks' outputs to change.
2. **One accelerogram.** `GroundMotionDescriptor` regenerates bit-identical samples from a seed (`SeededGenerator` is SplitMix64, portable across OS releases — unlike `SystemRandomNumberGenerator`). Track B's `BaseExcitationDriver` interpolates the *same array* Track A integrates.
3. **Verdict-authoritative.** The `DisplayContract` flows A → B only. Nothing flows B → A. Enforced structurally: `Core/Physics/` does not import RealityKit and `Core/Stage3D/` has no write access to `SimulationResult`.
4. **Bounded reconciliation.** ≤ 35 % assist, saturating, logged when it saturates.
5. **Honest UI.** No number rendered during S-14 is a physics-engine read-out. The live PGA meter reads the *accelerogram*, not the engine. The impact ticker fires on Track A's `t_failure` timeline, not on `CollisionEvents`.

```swift
// Core/Stage3D/RealityStage.swift
@MainActor
public protocol Stage3D: AnyObject {
    func build(scenario: SimulationScenario, room: ScannedRoom) async throws
    func setContracts(_ contracts: [ObjectID: DisplayContract])
    func play()
    func pause()
    func seek(to time: Double)
    func setRate(_ rate: Double)                    // 0.25 / 0.5 / 1.0 via CMTimebase
    func reset()
    var time: Double { get }
    var isFinished: Bool { get }
    var divergences: [ObjectID] { get }
    var onEvent: ((StageEvent) -> Void)? { get set }
    func focusCamera(on id: ObjectID?, animated: Bool)
    func snapshot(objectID: ObjectID?) async -> UIImage?
}

public enum StageEvent: Sendable {
    case stepped(time: Double)
    case objectFailed(ObjectID, Double)             // mirrors Track A's timeline
    case finished
    case contractViolated(ObjectID)
}
```

**Playback rate.** Sim time cannot outrun wall time (RealityKit advances at most one 1/60 s step per host tick), so `0.25×`/`0.5×` are implemented with a `CMTimebase` at that rate on `PhysicsSimulationComponent.clock`. There is no fast-forward; the transport bar's scrub *backwards* is implemented by `reset()` + fast re-simulation to the target step with rendering suppressed, capped at 3 s, otherwise it snaps to the nearest keyframe (we store transforms every 0.5 s).

## 4.8 Determinism policy

RealityKit physics measured **bit-identical across runs** in-process, but Apple gives no ABI or behaviour contract, and it is explicitly not guaranteed across OS versions, architectures, or body-insertion order. Therefore:

- **Track A is the only thing allowed to be golden-value tested.** It is pure Swift, uses only `Double`, `SeededGenerator`, and `Foundation` maths, and is deterministic by construction.
- **Track B is tested with tolerance-based physical assertions** ("did it topple", "is sliding within 15 % of analytic", "is energy non-increasing"), pinned to one CI simulator OS image, never on exact coordinates.
- Body insertion order into the stage is **sorted by `ObjectID.raw.uuidString`** so solver island ordering is stable.

---

# 5. Object understanding pipeline

## 5.0 The chain

```
CapturedRoom.Object  (category, attributes, dimensions, transform, confidence)
        │  ALWAYS, offline, free
        ▼
 [1] GEOMETRY PASS ─────────► mounting ✅ authoritative · archetype shortlist · stacking graph
        ▼
 [2] ON-DEVICE VISION ──────► ClassifyImageRequest (p/r-gated, allow-listed)
     (~50 ms/object)          RecognizeTextRequest (nameplates)  → archetype refinement
        ▼
 [3] PRIOR DATABASE ────────► ρ_eff(archetype) × V_bbox → mass, range, CoM, μ, η, fragility
        ★ THE ANCHOR ★        bundled JSON, curated, defensible on its own
        ▼
 - - - opt-in, ≤ 8 s, parallel, non-blocking - - -
 [4] LLM PASS ──────────────► gpt-5-mini · /v1/responses · strict json_schema
        ▼
 [5] MERGE ─────────────────► hard clamp → inverse-variance blend → weight cap
        ▼
 [6] PhysicalProfile ───────► §4 physics · §6 risk   (deterministic, ours, testable)
```

Five principles, each of which is a measured finding rather than a preference:

1. **RoomPlan is the detector; nothing else is.** iOS ships no general object-detection request (`RecognizeObjectsRequest` does not exist). We don't need one — RoomPlan localises objects in 3D at 91 % precision / 90 % recall @ IoU 0.30. We only need a classifier on a crop. This eliminates the entire YOLO/AGPL/model-size problem.
2. **Geometry beats ML wherever geometry can answer.** `mounting` from LiDAR is right essentially 100 % of the time; the LLM contradicted itself on the same photo (`wall_mounted` in one run, `on_top_of_furniture` in another).
3. **The prior is the anchor, not the fallback.** It is written to be defensible alone, so a network outage costs polish, not correctness.
4. **The LLM is a bounded correction.** The worst measured answer (gpt-4o's 40 kg where the truth was ~85 kg) must shift a 90 kg estimate to no worse than ~74 kg. Never absurd.
5. **The hazard verdict is deterministic code.** The LLM supplies *observations*. It never decides whether something is dangerous.

## 5.1 What we need, and where each field comes from

| Field | Authority | Rationale |
|---|---|---|
| `dimensions`, `transform` | **LiDAR, absolute** | ~1–3 cm accurate; nothing overrides it |
| `mounting` | **Geometry** | LLM used only to break a tie when box-bottom-to-floor is 5–15 cm |
| `archetype` | **LLM if confidence ≥ 0.5**, else Vision label, else RoomPlan category | This is *the* reason the cloud layer exists |
| `massKg` | Prior anchors, LLM corrects, hard-clamped | §5.6 |
| `comHeightFraction` | Prior default; LLM may move it **at most ±0.15** | Directly multiplies tip-over torque; unbounded is a safety bug |
| `material`, `containsGlass` | **LLM** | No on-device signal at all |
| `contentsCanFallOut` | LLM, but **forced `true`** when `StorageType == .shelf` | Open shelving always spills |
| `fragility` | LLM, floored by archetype (a refrigerator is never `veryFragile`) | |
| `staticFriction`, `kineticFriction`, `restitutionFactor` | **Table only** (§4.5) | Never asked of the LLM |
| `isAnchored` | **User only** | We must not guess "it's already bolted down" |
| tip-over risk / score / band | **Computed by us, never taken from the LLM** | Keeps the safety logic auditable and testable. The LLM's `tip_over_risk` is stored only as a telemetry disagreement signal |

## 5.2 [1] Geometry pass — deterministic, offline, first

```swift
// Core/Understanding/GeometryPass.swift
public struct GeometryPass: Sendable {
    public struct Output: Sendable, Equatable {
        public var mounting: Mounting
        public var archetypeShortlist: [Archetype]      // ranked, ≥ 1 entry always
        public var hints: [String]
        public var hostID: ObjectID?                    // stacking / support graph
        public var supportHeightM: Double
        public var distanceToSupportEdgeM: Double?
        public var isTooSmallToSimulate: Bool           // any dimension < 0.02 m
    }
    public func run(object: ScannedObject,
                    in room: RoomGeometrySnapshot,
                    siblings: [ScannedObject]) -> Output
}
```

Rules, evaluated in order:

| Signal | Rule | Resolves |
|---|---|---|
| `baseY − floorY < 0.05 m` | on the floor | `mounting = .freestandingFloor` |
| base within 5 cm of another object's top **and** footprint contained | stacked | `.onTopOfFurniture`, `hostID`, `supportHeightM` |
| `baseY − floorY > 0.4 m` and no host and depth < 0.25 m and a wall plane within 0.15 m of the back face | wall-hung | `.wallMounted` |
| `baseY − floorY ∈ [0.8, 1.2]` and a `sink`/`stove`/`dishwasher` sibling within 1.5 m | counter | `.countertop` |
| `category ∈ {sink, toilet, bathtub, dishwasher, oven, fireplace, stairs}` | fixture | `.builtInFixed` |
| `dy > 1.4 && dz < 0.45` | tall + shallow | shortlist: bookshelf, wardrobe, chinaHutch |
| `dy ∈ 0.7…1.3 && dz ∈ 0.4…0.6` | waist-high + deep | shortlist: **dresser**, sideboard |
| `dy < 0.7 && footprint > 0.5` | low + wide | shortlist: sideboardOrTVUnit, coffeeTable |
| `category == .television && dz < 0.15` | flat panel | `flatPanelTV`, area mass model |
| `aspect = dy / max(dx, dz) > 2.5` and on floor | slender freestanding | anchor-it candidate regardless of type |
| any dimension < 0.02 m | below the RealityKit contact margin | merge into host; excluded from Track B |

**Edge distance.** For `.onTopOfFurniture` / `.countertop`, `distanceToSupportEdgeM` = the perpendicular distance from the object's nearest vertical face to the support's nearest edge, computed in the support's local frame, clamped to ≥ 0.01 m. This single number decides the most common non-structural failure in the world — an object sliding off a shelf.

## 5.3 Crop capture

During the scan, `ScanFramePump` polls `arSession.currentFrame` at **1.0 fps** (never steals the `ARSession` delegate — RoomPlan owns that slot) and deep-copies each pixel buffer (holding an `ARFrame` stalls the camera pipeline and collapses scan quality).

For every object in the current live `CapturedRoom`, project its 8 box corners through `frame.camera.projectPoint(_:orientation:viewportSize:)`, take the union rect, inflate 12 %, and score the candidate:

```
score = projectedAreaFraction × (1 − 0.6·normalizedDistanceFromImageCentre)
        × trackingQualityFactor × (frame.camera.exposureDuration < 1/30 ? 1 : 0.7)
```

Keep the best crop per object. At scan end, encode each as JPEG at **≈ 0.8 MP, quality 0.8**, strip all EXIF by re-encoding from the `CVPixelBuffer` (never forward the original), and write to `crops/<objectID>.jpg`. Typical crop: ~0.2 MP after tight cropping, 25–60 KB.

**Face guard (before any upload):** run `DetectFaceRectanglesRequest` on the crop; if a face is found, skip the cloud call for that object entirely and mark `source: .prior`. Cheap insurance, and it makes the privacy copy in §5.7 literally true.

## 5.4 [2] On-device vision pass

```swift
// Core/Understanding/VisionPass.swift
public protocol VisionClassifying: Sendable {
    func analyse(crop: CGImage, object: ScannedObject) async throws -> VisionEvidence
}
public struct VisionEvidence: Codable, Sendable, Equatable {
    public var labels: [LabeledConfidence]     // ≤ 5, gated + allow-listed
    public var ocrStrings: [String]            // ≥ 3 chars
    public var hasFace: Bool
}
```

Both requests run in **one pass** over the image via `ImageRequestHandler.perform(classify, ocr, faces)`:

- `ClassifyImageRequest()` with `cropAndScaleAction = .scaleToFit` (furniture is not square). Results are gated by `hasMinimumPrecision(0.6, forRecall: 0.3)` — **this gate is the difference between a usable signal and noise** — then filtered through a furniture allow-list, then `prefix(5)`.
- `RecognizeTextRequest` with `recognitionLevel = .fast`, `minimumTextHeightFraction = 0.03`, `usesLanguageCorrection = false`. An appliance nameplate ("SAMSUNG RF28…") pins a model and therefore a mass to within a few kg. Cheap, offline, deterministic. Run it always.
- `DetectFaceRectanglesRequest` for the privacy guard.

`supportedIdentifiers` is read at runtime and logged on first launch (never hard-coded): the published 1303-label list is `revision1` while the Swift API exposes `revision2`, and if `dresser` turned up in revision 2 our archetype mapping should widen automatically.

**Known coverage.** Present and useful: `bookshelf, cabinet, table, desk, chair, armchair, swivel_chair, stool, bench, sofa, bed, television, computer_monitor, lamp, vase, decorative_plant, piano, refrigerator, oven, stove, microwave, dishwasher, kitchen_sink, toilet_seat, bath, clock, frame, curtain`. **Absent, and this is the gap:** `dresser, chest_of_drawers, wardrobe, armoire, nightstand, cupboard, sideboard, credenza, mirror, TV_stand`. A dresser is the single most-reported furniture tip-over fatality object, which is precisely why §5.5 exists.

**We ship no third-party model in v1.** YOLOv8/v11/v5 are AGPL-3.0 and would oblige us to open-source Ledge; converting weights to Core ML does not launder the licence. Apache-licensed detectors (DETR, YOLOX, RF-DETR) have COCO taxonomies with no `bookshelf`/`dresser` either. If telemetry later shows the gap costs us, the v2 move is a **Create ML classifier we own**, trained on our own crops with our own label set — not a YOLO.

**Label → archetype mapping** lives in `priors.json` so it is data, not code.

## 5.5 [4] The LLM pass

### 5.5.1 Transport

`POST https://api.openai.com/v1/responses` (via the proxy in §3.5), model **`gpt-5-mini`** pinned to the dated snapshot `gpt-5-mini-2025-08-07`, `reasoning.effort = "low"`, `store: false`, `max_output_tokens: 1200`.

Why `/v1/responses` and not `/v1/chat/completions`: it is the only endpoint exposing `reasoning.effort` (the single biggest latency lever on GPT-5-class models), `store: false` gives explicit per-request retention opt-out, the structured-output schema is inline rather than double-wrapped, and `usage.output_tokens_details.reasoning_tokens` lets us monitor cost drift.

Why `gpt-5-mini`: measured on the same crop and schema, `gpt-4o` answered 40 kg (35–45) at confidence **0.95** — wrong and overconfident, and it ignored "including contents"; `gpt-5-nano` was erratic and drifted the enum casing; `gpt-5-mini` answered 80 kg (60–120) at confidence 0.70 with the reasoning "particleboard carcass + heavy book load", which is the right answer with honest uncertainty. **Calibrated uncertainty is what makes the merge in §5.6 work at all** — an overconfident narrow range is worse than no answer.

### 5.5.2 Concurrency

**Do not batch.** Measured, 12 objects: one request with 12 images at `effort: low` took **33.8 s**; 12 parallel single-object requests took **6.7 s**. Output tokens generate serially inside one response, so batching serialises what could be concurrent. Batching also degraded quality through cross-item anchoring (two bookshelves got near-identical answers; a table inherited `contents_can_fall_out: true` from a neighbour). Independent requests are independently reasoned.

```
Concurrency cap: 8.  Per-request timeout: 12 s.  Room-level budget: 20 s.
Objects are ranked by risk first (tall+slender, high prior mass, TV, .storage)
so the most consequential answers land first.
Results stream into the UI as they arrive; never block the room on the slowest object.
```

Cost: measured **13 356 input + 4 699 output tokens** for a 12-object room ⇒ **≈ $0.013/room** at gpt-5-mini pricing. At 10 000 scans/month, $128/month. Cost is not a design constraint.

Prompt caching is currently inactive (our requests are ~857 input tokens; OpenAI's automatic caching needs ≥ 1024 of shared prefix). We therefore **inline an abbreviated density-prior table into the system prompt**, which both pushes the prefix past 1024 tokens (activating ~90 % input discount) and genuinely improves grounding. `prompt_cache_key` is set to a per-app-version constant.

### 5.5.3 The request

Per object, one user message with a text line then the image:

```
id=<objectID> | roomplan_category=storage | roomplan_attributes=StorageType.shelf
| dimensions_m: width=0.80 depth=0.28 height=2.02 (volume=0.453 m^3)
| floor_contact=true | room_section=bedroom
```

then `{"type":"input_image","image_url":"data:image/jpeg;base64,…","detail":"low"}`.

**`detail: "low"` always.** Measured, `low` and `high` produced materially identical answers (100 vs 110 kg, same type/material/mounting/fragility) while `high` cost several times the input tokens. Our crops are already tight around the object — cropping is exactly what `detail: high` is for, and we did it ourselves.

**The dimensions line must be explicit text.** Telling the model the LiDAR numbers and instructing it to trust them over its visual size impression is what makes mass estimates tractable at all.

`temperature` is **not sent** — GPT-5 reasoning models don't accept it.

### 5.5.4 System prompt (verbatim, verified)

```
You are a physical-properties estimator for a home earthquake/child safety app.
For each object you are given: a cropped photo, the RoomPlan category the device
assigned, and exact 3D dimensions in metres (width x depth x height) measured by
LiDAR. The dimensions are ground truth - trust them over your visual size
impression. Estimate mass from plausible material density and construction for the
observed volume, including typical contents (books on shelves, clothes in a
dresser). Prefer the specific real-world product archetype the photo most
resembles. If the photo is ambiguous, lower `confidence` and widen the mass range
rather than guessing narrowly. Answer only with the JSON object required by the
schema.

Reference effective bulk densities (kg per cubic metre of bounding-box volume,
including typical contents):
  bookshelf open loaded 200 · bookshelf empty 70 · bookshelf glass doors 190 ·
  dresser 160 · wardrobe 110 · nightstand 190 · sideboard/TV unit 150 ·
  filing cabinet loaded 320 · kitchen base cabinet 140 · sofa 55 · armchair 70 ·
  dining table 90 · coffee table 110 · dining chair 100 · bed 50 · desk 100 ·
  refrigerator 190 · stove/oven 240 · dishwasher 220 · washer/dryer 300 ·
  piano upright 430. Flat-panel TVs do not follow a volume model: use
  mass_kg ~= 11 * (screen width m * screen height m) + 2.
```

The clause *"lower confidence and widen the mass range rather than guessing narrowly"* is load-bearing and must not be edited without re-running the calibration harness.

### 5.5.5 The strict JSON schema (exact, binding)

```json
{
  "type": "object",
  "additionalProperties": false,
  "required": [
    "object_id", "object_type", "material_primary", "material_secondary",
    "mass_kg_estimate", "mass_kg_min", "mass_kg_max",
    "center_of_mass_height_fraction", "mounting", "fragility",
    "contains_glass", "contents_can_fall_out", "tip_over_risk",
    "confidence", "notes"
  ],
  "properties": {
    "object_id": { "type": "string", "description": "Echo of the id given in the prompt." },
    "object_type": { "type": "string",
      "description": "Specific everyday name, e.g. 'tall open bookshelf', 'chest of drawers', 'flat-screen TV on stand'." },
    "material_primary": { "type": "string",
      "enum": ["solid_wood","engineered_wood","metal","plastic","glass",
               "upholstered_fabric","leather","stone_or_ceramic","composite","unknown"] },
    "material_secondary": { "type": "array",
      "description": "Other materials present; empty array if none.",
      "items": { "type": "string",
        "enum": ["solid_wood","engineered_wood","metal","plastic","glass",
                 "upholstered_fabric","leather","stone_or_ceramic","composite"] } },
    "mass_kg_estimate": { "type": "number",
      "description": "Best point estimate of total mass in kg INCLUDING typical contents." },
    "mass_kg_min": { "type": "number", "description": "Low end of a plausible range in kg." },
    "mass_kg_max": { "type": "number", "description": "High end of a plausible range in kg." },
    "center_of_mass_height_fraction": { "type": "number", "minimum": 0.0, "maximum": 1.0,
      "description": "Height of centre of mass as a fraction of object height, 0.0 (floor) to 1.0 (top). Typical: 0.5 uniform, 0.35 bottom-heavy dresser, 0.6+ top-heavy loaded shelf." },
    "mounting": { "type": "string",
      "enum": ["freestanding_floor","wall_mounted","on_top_of_furniture",
               "ceiling_suspended","built_in_fixed","countertop","unknown"] },
    "fragility": { "type": "string", "enum": ["robust","moderate","fragile","very_fragile"] },
    "contains_glass": { "type": "boolean" },
    "contents_can_fall_out": { "type": "boolean",
      "description": "True if open shelves / unlatched drawers / loose items on top can spill during shaking." },
    "tip_over_risk": { "type": "string", "enum": ["low","medium","high"] },
    "confidence": { "type": "number", "minimum": 0.0, "maximum": 1.0,
      "description": "0.0-1.0 confidence in the overall classification." },
    "notes": { "type": "string", "description": "<=140 chars, what drove the estimate." }
  }
}
```

Schema facts verified live against the API, all of which are traps if got wrong:
- `minimum`/`maximum` on numbers **are accepted** under `strict: true`. They are *not* enforced by the decoder, so **validate client-side regardless**.
- `additionalProperties: false` **and** listing *every* property in `required` are both mandatory. Omit one and the request 400s.
- **Never put a sentinel like `"none"` in an enum.** An earlier schema did, and the model emitted `["metal","none"]` — a self-contradictory answer. Use an empty array.
- `output[0]` is a **`reasoning` item, not the message.** Always search `output` for `type == "message"`, then `content` for `type == "output_text"`.
- Truncation is real: with `max_output_tokens: 64` the API returned `status: "incomplete"`, `incomplete_details.reason == "max_output_tokens"`, and **no message at all** — not even partial JSON. Treat `status != "completed"` as retryable.

```swift
// Core/Understanding/ObjectLLMClient.swift
public protocol ObjectLLMClienting: Sendable {
    func refine(_ request: LLMObjectRequest) async throws -> LLMObjectProperties
}

public struct LLMObjectRequest: Sendable, Equatable {
    public var objectID: ObjectID
    public var roomPlanCategory: RoomPlanCategory
    public var attributes: [RoomPlanAttribute]
    public var dimensions: SIMD3<Float>
    public var floorContact: Bool
    public var sectionLabel: RoomSectionSpan.Label?
    public var jpeg: Data
}

public struct LLMObjectProperties: Codable, Sendable, Equatable {
    public var objectID: String
    public var objectType: String
    public var materialPrimary: MaterialClass
    public var materialSecondary: [MaterialClass]
    public var massKgEstimate: Double
    public var massKgMin: Double
    public var massKgMax: Double
    public var centerOfMassHeightFraction: Double
    public var mounting: Mounting
    public var fragility: Fragility
    public var containsGlass: Bool
    public var contentsCanFallOut: Bool
    public var tipOverRisk: String            // stored for telemetry ONLY, never used
    public var confidence: Double
    public var notes: String
}

public enum LLMError: Error, Sendable {
    case incomplete(reason: String)
    case noMessage
    case rateLimited(retryAfter: TimeInterval?)
    case unauthorized
    case decoding(any Error)
    case timedOut
}
```

### 5.5.6 Retry and failure

| Condition | Behaviour |
|---|---|
| `429`, `5xx` | Exponential backoff, full jitter, base 500 ms, factor 2, **max 2 retries**, honour `Retry-After`. Added latency bounded ≈ 3 s. |
| Timeout (12 s) | Do **not** retry if the room budget is nearly spent; fall through to prior. |
| `status: "incomplete"` | Retry **once** with `max_output_tokens` doubled. |
| Decode/validation failure | Retry once, then prior. |
| `400`/`401`/`403` | **Never retry.** Disable the cloud layer for the session, one non-modal toast, telemetry counter. |
| Face detected in crop | Skip entirely, `source: .prior`. |

Every call is idempotent and side-effect-free, so retries are always safe.

## 5.6 [3] + [5] The prior and the merge

### 5.6.1 The prior database

`Resources/Data/priors.json`, loaded once into `PriorDatabase`. One record per `Archetype`:

```json
{
  "archetype": "bookshelfOpenLoaded",
  "displayName": "Tall bookcase",
  "rhoEff": 200, "rhoMin": 150, "rhoMax": 280,
  "massMinKg": 12, "massMaxKg": 320,
  "comHeightFraction": 0.50,
  "footing": "wood",
  "restitutionEta": 0.90,
  "fragilityFloor": "moderate",
  "containsGlassDefault": false,
  "contentsCanFallOutDefault": true,
  "massModel": "volume",
  "roomPlanCategories": ["storage"],
  "visionLabels": ["bookshelf", "furniture"],
  "mitigationIDs": ["anchor-tall-furniture", "shelf-lip", "load-bottom-first"],
  "secondaryHazard": "none"
}
```

Densities (kg/m³ of *bounding-box* volume, contents included) — the full table from research §7.1, plus the seismic doc's §6.1 class priors as the fallback layer:

| Archetype | ρ_eff | Range | CoM frac |
|---|---|---|---|
| Bookshelf, open, loaded | 200 | 150–280 | 0.50 |
| Bookshelf, open, empty | 70 | 50–95 | 0.45 |
| Bookshelf, glass doors | 190 | 150–260 | 0.50 |
| Dresser / chest of drawers | 160 | 110–220 | **0.35** |
| Wardrobe / armoire | 110 | 80–160 | 0.45 |
| Nightstand | 190 | 140–260 | 0.40 |
| Sideboard / TV unit | 150 | 100–210 | 0.40 |
| Filing cabinet, loaded | 320 | 240–450 | 0.35 |
| Kitchen base cabinet | 140 | 100–200 | 0.45 |
| China hutch, loaded | 131 | 100–190 | **0.55** |
| Sofa | 55 | 40–80 | 0.45 |
| Armchair | 70 | 50–100 | 0.45 |
| Dining table | 90 | 60–140 | 0.55 |
| Coffee table | 110 | 70–170 | 0.50 |
| Dining chair | 100 | 60–160 | 0.50 |
| Office chair | 33 | 25–55 | 0.35 (castors, μ = 0.02) |
| Bed (frame + mattress) | 50 | 35–75 | 0.60 |
| Desk | 100 | 70–150 | 0.55 |
| Refrigerator | 190 | 150–250 | 0.45 |
| Stove / oven | 240 | 190–320 | 0.45 |
| Dishwasher | 220 | 170–290 | 0.45 |
| Washer / dryer | 300 | 230–400 | 0.40 |
| Microwave | 250 | 180–350 | 0.45 |
| Piano, upright | 430 | 350–550 | 0.45 (castors, μ = 0.05) |
| Aquarium + stand | 356 | 280–450 | 0.55 |
| Plant pot, large (moist soil) | 619 | 450–800 | 0.42 |
| Vase, ceramic | 317 | 200–450 | 0.42 |
| Floor lamp | 35 | 25–55 | **0.28** (weighted base) |
| Water heater (full) | *fixed* | 40 gal 206 kg · 50 gal 250 kg | 0.50 |
| Toilet | *fixed* | 35–55 kg | 0.40 |
| Bathtub, acrylic / cast iron | *fixed* | 25–40 / 100–160 kg | 0.35 |
| **Flat-panel TV** | *area* | `m = 11·(W·H) + 2` kg | 0.50 |
| Mirror, wall | 571 | 400–750 | 0.50 |
| Framed picture | 208 | 150–300 | 0.50 |

```
m_prior = clamp(ρ_eff · V_bbox, m_min, m_max)
low     = clamp(ρ_min · V_bbox, m_min, m_max)
high    = clamp(ρ_max · V_bbox, m_min, m_max)
```

**Loading multiplier.** If the archetype is case-goods/shelving and the user (or the LLM's `contents_can_fall_out` + `object_type`) indicates loading: × 1.0 empty / × 2.0 half / × 3.5 full. Default is the *loaded* archetype variant, because an empty bookcase in a lived-in home is the exception.

### 5.6.2 CoM height

`h_cm = comHeightFraction · H`, with these deterministic adjustments applied *before* any LLM input:

- `+0.05` if a heavier object is stacked on top (also handled exactly by the stacking combine of §4.4).
- `−0.10` for weighted-base items (floor lamps, standing fans, coat racks).
- `−0.08` if the user marks "heavy items on the bottom shelves" — and this is surfaced as a **free mitigation**: moving `h_cm` from ~0.55 H to ~0.40 H raises `a_rock` by ~37 %.

**The LLM may move `comHeightFraction` by at most ±0.15 from the prior**, and the result is clamped to `[0.20, 0.75]`. An unbounded CoM is a safety bug, not an inaccuracy: it multiplies the tip-over torque directly.

### 5.6.3 The merge (binding implementation)

```swift
// Core/Understanding/PropertyMerger.swift
public struct PropertyMerger: Sendable {
    public struct MassEstimate: Sendable, Equatable {
        public var kg: Double, low: Double, high: Double
        public var source: PhysicalProfile.ProfileSource
    }

    public func mergeMass(prior: MassEstimate,
                          llm: LLMObjectProperties?) -> MassEstimate {
        guard let llm, llm.confidence >= 0.35 else { return prior }

        // 1. HARD CLAMP. The LLM can move the answer; it can never break physics.
        //    Generous enough for a genuine archetype correction (bookshelf→dresser
        //    ≈ 0.8×, empty→loaded ≈ 3×); tight enough that a hallucinated 5 kg or
        //    900 kg bookcase is impossible.
        let floor   = prior.low  * 0.40
        let ceiling = prior.high * 2.50
        let clamped = min(max(llm.massKgEstimate, floor), ceiling)

        // 2. Sanity-gate the LLM's own interval. An inverted or absurd range means
        //    the whole answer is untrustworthy.
        guard llm.massKgMin > 0,
              llm.massKgMax >= llm.massKgMin,
              llm.massKgMax / max(llm.massKgMin, 0.1) < 20 else { return prior }

        // 3. Inverse-variance blend. Ranges are treated as ±2σ.
        let sPrior = (prior.high - prior.low) / 4
        // 3a. FLOOR σ_LLM AT 15 % OF THE ESTIMATE. No vision model deserves ±6 %.
        let sLLM   = max((llm.massKgMax - llm.massKgMin) / 4, 0.15 * clamped)
        let wPrior = 1 / (sPrior * sPrior)
        // 3b. CAP THE LLM WEIGHT AT 2× THE PRIOR'S. A bad answer degrades the
        //     estimate; it never destroys it.
        let wLLM   = min(llm.confidence / (sLLM * sLLM), 2 * wPrior)

        let mu    = (prior.kg * wPrior + clamped * wLLM) / (wPrior + wLLM)
        let sigma = (1 / (wPrior + wLLM)).squareRoot()
        return MassEstimate(kg: mu,
                            low:  max(mu - 2 * sigma, floor),
                            high: min(mu + 2 * sigma, ceiling),
                            source: .llmRefined)
    }
}
```

Steps **3a** and **3b** are not optional and are individually unit-tested. Without them, the measured gpt-4o answer (40 kg, ±5 kg, confidence 0.95) carries 33× the prior's weight and drags an 86 kg estimate to 41.5 kg. With them it lands at ≈ 74 kg — noticeably worse, never absurd. **That is the property we are buying.**

Worked example, from the real measured response:

```
prior (storage/shelf, 0.453 m³, ρ=200):   90.6 kg, range 68–127
LLM (gpt-5-mini):                          80 kg, range 60–120, confidence 0.70
clamp bounds [27.2, 317]                 → 80 passes untouched
σ_prior = 14.8, σ_LLM = max(15.0, 12.0) = 15.0
w_prior = 0.00457, w_LLM = min(0.00311, 0.00914) = 0.00311
→ μ = 86.3 kg, σ = 9.9, range 66–106 kg          ✓ tighter than either input,
                                                    and sitting on the true value
```

### 5.6.4 Fallback chain, in order

For every field, the first available source wins:

```
massKg:            userOverride → merge(prior, llm) → prior → category-average prior
                                                    → ρ = 150 kg/m³ × V (last resort)
archetype:         userOverride → llm(conf ≥ 0.5) → vision label map
                                → geometry shortlist[0] → roomPlanCategory default → .unknown
mounting:          geometry (always wins) → llm (only for the 5–15 cm ambiguous band) → .unknown
comHeightFraction: userOverride → clamp(prior ± llmDelta, ±0.15) → prior → 0.50
material:          llm → archetype default → .unknown
containsGlass:     llm → archetype default → false
contentsCanFallOut:StorageType.shelf ⇒ true → llm → archetype default → false
fragility:         max(llm, archetypeFloor) → archetype default → .moderate
friction:          table[footing][floorFinish]  (no other source, ever)
isAnchored:        userOverride → false
```

Every level of that chain is reachable in tests, and §7.3 asserts each one.

## 5.7 Privacy, opt-in and degradation

**Default is OFF.** `UserProfile.aiRefinementEnabled` starts `false`. The consent sheet is shown once, immediately before the first cloud call would happen (i.e. on the first S-11), with two equal-weight buttons:

> **Smarter object details (optional)**
> Ledge can send a small cropped photo of each piece of furniture to OpenAI to identify what it is and estimate its weight more accurately. Photos are sent over an encrypted connection, are not used to train any model, and are not stored by Ledge. Your room layout, floor plan, and location never leave your device.
> **[ Use smarter details ]** **[ Keep everything on-device ]**

Every clause is made literally true by: sending only the crop (never a full frame — no faces, no room context, no window views); `store: false` on every request (verified honoured); the face-detection guard; full EXIF stripping by re-encoding from the pixel buffer; a request body containing only a UUID, dimensions, a category string and the JPEG; and the key living in a Worker secret, never in the bundle.

**Degradation ladder** (from research §8.2, binding):

| Condition | Behaviour |
|---|---|
| Network + token + opted in | Full pipeline; cards fill progressively |
| Opted out | On-device + prior only. **Never prompt again in-session.** |
| No network at scan time | On-device + prior. Crops are already on disk; offer "Refine details" on S-15 when connectivity returns |
| Timeout / 429 / 5xx after retries | That object keeps prior values, `source: .prior` |
| 401 | Disable cloud for the session, one toast, telemetry |
| No LiDAR | Whole pipeline unreachable; S-08 demo rooms instead |

**Non-negotiable:** the app is fully useful with zero network. Every UI surface renders from prior-only data with no empty state. The LLM makes it *better*, never *possible*.

**Show the uncertainty.** Because we track `low`/`high` honestly, the UI shows **"about 86 kg (66–106 kg)"**, never "86 kg", and badges the source: an `AI-refined` chip where `source == .llmRefined`, `Estimated` otherwise.

## 5.8 The builder

```swift
// Core/Understanding/ObjectProfileBuilder.swift
public protocol ObjectUnderstanding: Sendable {
    /// Runs geometry + vision + prior for every object, then (if enabled) the LLM pass
    /// concurrently, streaming partial results. Never throws for a per-object failure.
    func buildProfiles(
        for room: ScannedRoom,
        crops: [ObjectID: Data],
        allowCloud: Bool,
        progress: @Sendable (UnderstandingProgress) -> Void
    ) async -> [ObjectID: PhysicalProfile]
}

public enum UnderstandingProgress: Sendable {
    case geometryComplete(objectCount: Int)
    case visionComplete(ObjectID, archetype: Archetype)
    case priorComplete(ObjectID, massKg: Double)
    case llmComplete(ObjectID, source: PhysicalProfile.ProfileSource)
    case llmUnavailable(reason: String)
    case finished
}
```

Telemetry records `|m_llm − m_prior| / m_prior` per object. Every disagreement is a labelled data point, and improving `priors.json` from them is the compounding asset — worth more than any model change.

---

# 6. Risk scoring

## 6.0 Basis

FEMA E-74 (*Reducing the Risks of Nonstructural Earthquake Damage — A Practical Guide*, FEMA/ATC 2012) inventories nonstructural components and rates three consequence dimensions — **Life Safety, Property Loss, Functional Loss** — qualitatively as High/Moderate/Low, then crosses that with seismic demand and prescribes a mitigation detail. E-74 is deliberately qualitative; Ledge needs a number. The rubric below preserves E-74's three dimensions, grounds the *likelihood* term in the physics of §4 rather than a lookup table, and grounds the *injury* term in published impact-energy thresholds.

## 6.1 The formula

```
RISK = 100 · L^0.7 · C          clipped to [0, 100]
```

- `L ∈ [0,1]` — probability the object fails.
- `C ∈ [0,1]` — consequence if it does.
- The **0.7 exponent** deliberately keeps low-probability / high-consequence items (a 250 kg piano; a full water heater) from scoring near zero. This matches how practitioners actually triage.

## 6.2 Likelihood L — from the physics

Primary path, from the §4.6.2 ensemble at the user's chosen shaking level, on **the object's own amplified motion**:

```
P_OT    = fraction of realisations reaching OVERTURNED
P_FALL  = fraction with slide_net > distanceToSupportEdgeM     (shelf/counter objects)
P_ANCH  = 1 if F_demand/F_capacity > 1 else F_demand/F_capacity (wall-mounted)
P_SLIDE = fraction with slide_net > 0.15 m                      (walking appliances, egress)

L = max(P_OT, P_FALL, P_ANCH, 0.5 · P_SLIDE)
```

Screening path, used only for the S-13 live readout and the fast preview (never for the report):

```
margin_a = a_floor / (g · tan α)
margin_v = PGV_floor / (1.6 · Δv_min)
L_screen = clamp( min(margin_a, margin_v)^1.5 − 0.15 , 0 , 1 )
```

The screen's exponent and offset are calibrated against the full solver on 500 synthetic object/record pairs; `ScreeningCalibrationTests` asserts mean |L_screen − L_full| < 0.12 and that the screen never *under*-predicts by more than 0.05 (it may over-predict).

## 6.3 Consequence C — seven weighted factors

```
C = clamp( Σ wᵢ · fᵢ , 0 , 1 )        Σ wᵢ = 1.00
```

| # | Factor | wᵢ | Scoring rule (0 → 1) |
|---|---|---|---|
| 1 | **Impact energy on a person** | **0.28** | `E = m·g·Δh`, `Δh = h_cm` for overturning, `= z_support + h_cm` for a falling object. `f = clamp(log10(E/5) / log10(500/5), 0, 1)`. Anchors: 5 J → 0.0 · 25 J → 0.35 · **50 J → 0.50** (EN 397 = 49 J, EN 812 = 50 J industrial-helmet impact limits) · 150 J → 0.74 · ≥ 500 J → 1.0 |
| 2 | **Occupant exposure zone** | **0.22** | Is a bed / crib / sofa / desk chair centroid within the **strike radius** (= object height H + 0.3 m) of the object footprint? `1.0` bed or crib (person is prone, asleep, cannot react) · `0.8` sofa/armchair/desk · `0.5` walking path or room centre · `0.15` a corner nobody occupies. × 1.0 in bedrooms, × 0.85 elsewhere |
| 3 | **Fall height above floor** | **0.14** | `f = clamp(z_top / 2.0, 0, 1)`; × 1.15 (capped at 1.0) if the object's centroid sits in the head-strike band `z ∈ [1.3, 2.0]` m |
| 4 | **Egress blockage** | **0.12** | `1.0` if the toppled footprint intersects a doorway swing or reduces a path below **0.815 m** (32 in, IBC 1010.1.1 clear width) · `0.6` if it blocks the only way out of the room · `0.3` a secondary path · `0` otherwise. Toppled footprint = a rectangle of depth `H` extending from the tipping edge |
| 5 | **Glass / laceration** | **0.10** | `1.0` unlaminated glass ≥ 0.5 m² at ≥ 1.0 m height (mirrors, glass cabinet doors, aquaria) · `0.7` glass 0.1–0.5 m² · `0.4` ceramic/porcelain · `0.15` framed picture with glass · `0` non-brittle |
| 6 | **Mass** (crush/pin risk, independent of energy) | **0.08** | `f = clamp(log10(m/5) / log10(250/5), 0, 1)`. 5 kg → 0 · 25 kg → 0.41 · 75 kg → 0.69 · ≥ 250 kg → 1.0 |
| 7 | **Secondary hazard** | **0.06** | `1.0` gas appliance or gas-fired water heater (flexible-connector rupture → fire; >50 % of post-Northridge residential fires came from water heaters) · `0.9` fuel/chemical container · `0.7` live electrical · `0.6` water (aquarium, water heater — flood) · `0` inert |

**Strike-zone geometry** (`Core/Risk/StrikeZone.swift`) is computed from the room graph: the toppled rectangle is projected onto the floor plane in the tipping direction determined by the object's smaller horizontal dimension and its nearest wall (objects topple *away* from a backing wall). Bed/crib/sofa centroids come from `ScannedObject`s with those archetypes; doorways from `OpeningSpan` with `kind ∈ {door, openDoor, opening}`.

## 6.4 Modifiers (applied after the weighted sum)

| Modifier | Effect |
|---|---|
| Object marked **already anchored** | `L ← L × 0.10` (anchorage reduces, does not eliminate — ASCE anchorage carries an `R_p` ductility allowance) |
| **Castors, unlocked** | `L ← min(1, L × 1.6)` and factor 4 × 1.5 |
| Room is a **bedroom** | `C ← min(1, C × 1.10)` |
| Egress-obstruction-only and mass < 3 kg | `C ← C × 0.6` |
| **Child-occupied room** (crib / toddler bed detected) | `C ← min(1, C × 1.20)` — shorter, less able to react; CPSC furniture-tipover fatalities are overwhelmingly children |

## 6.5 Hard overrides (floors, applied last)

| Condition | Rule | Why |
|---|---|---|
| Unstrapped water heater (gas **or** electric) | `score = max(score, 55)` → **High minimum** | California H&SC §19211 legally requires strapping; IRC P2801.8 requires it in SDC D. The fire/flood consequence is not captured by an in-room injury model |
| Unstrapped freestanding gas range | `score = max(score, 55)` | ANSI Z21.1 / UL 858 require an anti-tip bracket |
| Anything (shelf, picture, mirror, TV) mounted **above a bed or crib** | `score = max(score, 75)` → **Severe minimum** | The single highest-value piece of advice E-74 and every state hazard-hunt guide gives |
| Leaning full-length mirror | `score = max(score, 50)` → **High minimum** | Documented injury source: large glass area, falls at head height, common in bedrooms |
| Dresser / clothing storage unit in a child-occupied room, unanchored | `score = max(score, 60)` | ASTM F2057 / STURDY Act context |

Overrides are recorded in `RiskAssessment.overrideApplied` and shown to the user by name — never silently.

## 6.6 Bands

| Score | Band | Colour | Action copy |
|---|---|---|---|
| **0–24** | **Low** | `positive` `#197849` | "No action needed." |
| **25–49** | **Moderate** | `caution` `#8A5A00` | "Worth a cheap fix — putty, latches, or moving it." |
| **50–74** | **High** | `warning` `#C13800` | "Anchor it. This is likely to fail and likely to hurt someone or block your way out." |
| **75–100** | **Severe** | `negative` `#C81534` | "Anchor it before you sleep in this room again." |

## 6.7 Worked examples (asserted verbatim in `RiskScorerTests`)

**(a) Tall loaded bookcase**, 140 kg, 0.80 × 0.30 × 1.90, b = 0.15, h_cm = 0.99, next to a bed, blocks the bedroom door. MMI VIII floor motion (PFA 0.55 g, PGV 45 cm/s).

```
tan α = 0.152 → a_rock = 0.152 g; margin_a = 3.6
α = 8.6°, Δv_min = 0.176 m/s; margin_v = 0.45/(1.6·0.176) = 1.60
L = 1.0
f1 E = 140·9.81·0.99 = 1360 J → 1.0 (0.280)
f2 bed in strike zone → 1.0 (0.220)
f3 z_top 1.9 → 0.95 (0.133)
f4 blocks the bedroom door → 1.0 (0.120)
f5 no glass → 0 · f6 m=140 → 0.85 (0.068) · f7 inert → 0
C = 0.821 → ×1.10 bedroom = 0.903
RISK = 100 · 1.0^0.7 · 0.903 = 90 → SEVERE     ✓ the archetypal killer
```

**(b) 55″ TV**, 16 kg, on a 0.6 m credenza, living room, sofa 2 m away.

```
b = 0.125, h_cm = 0.43, tan α = 0.29 → margin_a = 1.90
Δv_min = 0.286 → margin_v = 0.98 → L_screen = 0.82
f1 E = 16·9.81·1.03 = 162 J → 0.75 (0.210)
f2 sofa outside the 0.8 m strike radius → 0.5×0.85 = 0.425 (0.094)
f3 z_top 1.4 → 0.70×1.15 = 0.805 (0.113)
f4 0 · f5 glass panel 0.85 m² → 0.7 (0.070) · f6 0.30 (0.024) · f7 live electrical 0.7 (0.042)
C = 0.553
RISK = 100 · 0.82^0.7 · 0.553 = 47 → MODERATE (top of band)
```

**(c) Unstrapped 50-gal water heater**, 250 kg full, garage.

```
b = 0.28, h_cm = 0.75, tan α = 0.373 → margin_a = 1.47
Δv_min = 0.480 → margin_v = 0.586 → L_screen = 0.30
C = 0.625  →  RISK = 100 · 0.30^0.7 · 0.625 = 27
OVERRIDE: unstrapped water heater → max(27, 55) = 55 → HIGH     ✓
```

## 6.8 Honesty requirements (binding)

1. **Publish the rubric in-app.** S-16 shows all seven factors, their weights, their values and their point contributions. S-20 shows the formula.
2. **Report the band as the headline; the number is secondary.** The number's precision is not real.
3. **State the residual uncertainty** on S-15 and S-20: μ is ±25 %, mass is ±30 %, `Δv_min` ±20 %, and the overturning boundary is **genuinely non-monotonic** — a larger pulse can leave a block standing that a smaller one topples. **A "Low" is not a guarantee.**
4. **Never present RoomPlan output as survey-grade.** Typical dimensional error is 1–3 cm; a documented case measured a 6.45 m wall as 6.82 m (+5.7 %).
5. **Show the ensemble size** wherever a probability is shown ("Based on 24 simulated ground motions").

## 6.9 Mitigation catalogue

`Resources/Data/mitigations.json`, keyed by ID, mapped to archetypes in `priors.json`. Straight from FEMA E-74 Chapter 6 plus FEMA 528.

| ID | Object class | Detail | E-74 |
|---|---|---|---|
| `anchor-tall-furniture` | Bookcase, shelving, wardrobe, hutch | 2 × steel L-brackets, ¼″ × 2½″ lag screws into studs at 400 mm o.c.; or flexible nylon straps at the top corners | §6.4.1 |
| `shelf-lip` | Open shelving | Shelf lips / restraining bars / bungee across the shelf front | §6.4.1 |
| `load-bottom-first` | Any shelving | Heavy items on the bottom shelf. Moves h_cm from ~0.55 H to ~0.40 H, raising `a_rock` ~37 %. **Free.** | §6.4.1 |
| `door-latches` | Cabinets, hutches | Positive latches (child-safety push, magnetic touch, barrel bolt). Ordinary magnetic catches release under shaking | §6.4.3 |
| `anti-tip-kit` | Dresser, chest of drawers | ASTM F2057 anti-tip strap/bracket to studs; drawer stops | §6.4.1 |
| `range-anti-tip` | Freestanding range | Rear-foot anti-tip bracket (ANSI Z21.1 / UL 858) + flexible gas connector, never rigid pipe | §6.5 |
| `appliance-strap` | Refrigerator, washer, dryer | Two straps (top and bottom third) to studs; lock castors | §6.4.2 |
| `water-heater-straps` | Water heater | **Two** straps (upper and lower third), 24-ga × ¾″ plumber's tape ≥ 2 wraps or a proprietary EQ kit, ¼″ × 3″ lags into studs, ≥ 100 mm clear of controls; flexible water **and** gas connectors mandatory | §6.5.1 |
| `tv-tether` | TV on furniture | Two nylon straps rated ≥ 2× TV weight, VESA holes → furniture back or stud. Better: wall-mount | §6.4.5 |
| `tv-wall-mount` | Wall TV | Lag screws into studs, not drywall anchors; mount rated ≥ 4× TV weight; safety tether | §6.4.5 |
| `museum-putty` | Shelf contents ≤ 5 kg | Putty/wax/quake gel under the base. Holds ~4–5 kg at 1–2 g. Small stuff only | §6.4.7 |
| `closed-hooks` | Mirrors, framed art | Closed hooks or two-point wire + screw eyes into studs; earthquake hangers; safety film on large mirrors. **Never a single open hook** | §6.4.4 |
| `remove-above-bed` | Anything above a bed or crib | **Move it.** No shelf, picture, mirror or TV above a bed or crib | §6.4 |
| `lock-castors` | Piano, castored furniture | Lock or remove castors; cups/chocks; strap to wall | §6.4 |
| `anti-slip-mat` | Sliding appliances, small furniture | Silicone/TPE anti-slip mat, μ ≈ 1.10 | §6.4 |
| `relocate` | Floor lamps, tall plants | Move away from beds and paths; weighted base; tether | §6.4 |

Each entry carries a `MitigationEffect` so §4.6's `rescore` can compute the honest "After this fix" number:

```
anchor-tall-furniture → setsAnchored: true            → L × 0.10
load-bottom-first     → comHeightDelta: −0.08         → a_rock × ~1.37
anti-slip-mat         → frictionMultiplier: μ → 1.10  → changes the slide/rock branch
shelf-lip             → eliminatesFallOff: true       → P_FALL = 0
remove-above-bed      → removesObject: true           → score 0, override cleared
```

### 6.9.1 Anchorage sizing (shown in the detail, sourced from ASCE 7-16 Eq. 13.3-1)

This is the **one** place `R_p` legitimately appears — sizing hardware, not simulating motion.

```
F_p = 0.4 · a_p · S_DS · W_p · (1 + 2z/h) / (R_p/I_p),   a_p = 1.0, R_p = 1.5, I_p = 1.0
bounded by  0.3·S_DS·I_p·W_p  ≤  F_p  ≤  1.6·S_DS·I_p·W_p
```

Worked and shown in-app: a 140 kg bookcase on the second floor of a 2-storey house (`z/h = 0.5`, `S_DS = 1.0`) needs `0.533 × 140 × 9.81 = 732 N`, split over 2 brackets = **366 N each**. A ¼″ × 2½″ lag into a stud has ~2.7 kN withdrawal capacity — comfortably adequate. **A drywall toggle (0.2–0.35 kN) is not.** The app says exactly that.

```swift
// Core/Risk/RiskScorer.swift
public protocol RiskScoring: Sendable {
    func score(outcome: EnsembleOutcome,
               object: ScannedObject,
               context: RiskContext) -> RiskAssessment
}
public struct RiskContext: Sendable {
    public var building: BuildingContext
    public var geometry: RoomGeometrySnapshot
    public var siblings: [ScannedObject]
    public var floorPGAInG: Double
    public var floorPGVCmS: Double
}
public protocol MitigationCataloging: Sendable {
    func mitigations(for archetype: Archetype, assessment: RiskAssessment) -> [Mitigation]
    func mitigation(id: String) -> Mitigation?
}
```

---

# 7. Testing strategy

## 7.0 The shape of the pyramid

| Layer | Count | Runtime | Where |
|---|---|---|---|
| Pure unit tests (`Core/`, no UIKit, no RealityKit) | ~320 | < 6 s total | Any simulator, any Mac |
| RealityKit headless physics agreement | 12 | ~90 s (real-time capped) | One pinned simulator |
| Snapshot tests (design system + key screens) | ~60 | ~40 s | One pinned simulator, one device size |
| UI flow tests (XCUITest, driven by XcodeBuildMCP) | 8 | ~5 min | Booted simulator |

**Coverage gates:** `Core/Seismic` ≥ 95 %, `Core/Physics` ≥ 95 %, `Core/Understanding` ≥ 90 %, `Core/Risk` ≥ 95 %, `Core/Persistence` ≥ 90 %. Enforced in CI from `get_coverage_report`.

Swift Testing (`@Test`, `#expect`) for everything new; the existing XCTest files stay as-is and are migrated opportunistically. Headless RealityKit tests stay in XCTest because they need main-thread run-loop pumping.

## 7.1 Physics — the specific numeric assertions

These are the assertions that prove the physics is right. Each is stated as it will be written.

### 7.1.1 `RigidBlockSolverTests` — closed-form oracles

| # | Test | Assertion | Tolerance |
|---|---|---|---|
| P1 | **Static overturning threshold.** Ramp `a` slowly from 0 on a block with b = 0.15, h_cm = 0.90 (tan α = 0.1667) | Uplift begins at `a = 0.1667 g` | ±2 % |
| P2 | **Static sliding threshold.** Same block, μ_s = 0.35, tan α = 0.50 (b = 0.45, h = 0.90) | Sliding begins at `a = 0.35 g` and the block **never rocks** | ±2 % |
| P3 | **Mode branch.** μ_s = 0.70 (carpet), tan α = 0.15 | `dominantMode == .rocking`; with μ_s = 0.14 on the same block, `.sliding` | exact |
| P4 | **Free-rocking period.** Release from θ₀ = 0.5α, no excitation, r = 1 | `T = (4/p)·cosh⁻¹(1/(1−0.5)) = (4/p)·1.31696` | ±3 % |
| P5 | **Rocking softening.** Release from θ₀ = 0.9α | Period ≥ 2.0 × the θ₀ = 0.5α period (T → ∞ as θ₀ → α) | monotone |
| P6 | **Impact restitution.** Free rocking, r = 0.87 | Successive peak amplitude ratio consistent with energy ratio r²; after n impacts, `θ_n/θ_0` within 5 % of the analytic decay | ±5 % |
| P7 | **Energy conservation.** Free rocking, r = 1.0, 20 s | Total energy drift < 0.5 % | 0.5 % |
| P8 | **Rectangular-pulse sliding, closed form.** `a_p = 0.40 g`, `t_d = 0.5 s`, μ_k = 0.3 | `Δv = (a_p − μ_k g)·t_d = 0.49 m/s`; `d = 0.163 m` | ±2 % |
| P9 | Same, `a_p = 0.60 g` | `Δv = 1.47 m/s`, `d = 0.735 m` | ±2 % |
| P10 | Same, `a_p = 0.30 g` (= μ_k g exactly) | `d = 0` — no slip | exact |
| P11 | **Δv_min velocity criterion.** Tall bookshelf b = 0.15, h_cm = 1.00, α = 8.53° | `Δv_min = 0.176 m/s` from `(1/cos α)·√(8gR(1−cos α)/3)` | ±1 % |
| P12 | Refrigerator b = 0.375, h_cm = 0.90, α = 22.6° | `Δv_min = 0.686 m/s` | ±1 % |
| P13 | **El Centro NS ×1.0**, block b = 0.15, h_cm = 1.00 (2b=0.20, 2h=1.80), μ = 0.5 | **Rocks but does NOT overturn**; `tipRatio < 1.0`; `impactCount ∈ 4…12` | tipRatio ±0.15 |
| P14 | **El Centro NS ×2.0**, same block | **Overturns.** `behaviour == .overturned` | must match |
| P15 | **Size effect (self-similarity).** Double every dimension of P13's block (same α) | Overturning PGA increases by **1.4–2.0×**; strictly monotone increasing across 4 sizes | monotone, factor ∈ [1.3, 2.2] |
| P16 | **Near-miss discrimination.** A block reaching θ = α with θ̇ < 0 | `behaviour != .overturned` — it falls back | exact |
| P17 | **Vertical modulation.** Same record with `a_v` = 0 vs V/H = 0.65 | Sliding onset time is **earlier** with vertical; `slideNet` differs by > 5 % | directional |
| P18 | **Ballistic.** `a_v < −g` for 0.1 s | Mode enters free-flight; normal force ≤ 0 recorded | exact |
| P19 | **Shelf fall-off.** Vase, `distanceToSupportEdgeM = 0.08`, slide_net 0.15 m | `behaviour == .fellOffSupport`; `impactEnergy = m·g·(z_support + h_cm)` | ±1 % |
| P20 | **Anchored object.** `isRestrained = true` at MMI IX | `behaviour == .restrained`, `L ≤ 0.10 × unrestrained L` | exact |
| P21 | **Determinism.** Same `SimulationScenario` run twice | Byte-identical `SimulationResult` after removing timestamps | exact |
| P22 | **Aspect-ratio sweep.** h/b ∈ {1, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10} | `a_rock` = {1.00, 0.667, 0.500, 0.400, 0.333, 0.250, 0.200, 0.167, 0.125, 0.100} g | ±0.5 % |
| P23 | **Housner r vs α.** α ∈ {8.53°, 15.95°, 22.62°, 18.9°} | `r_Housner` = {0.967, 0.887, 0.778, 0.843} | ±0.5 % |
| P24 | **r validity guard.** α = 60° (> 54.7°) | Solver forces the sliding branch, does not emit a negative `r` | exact |

### 7.1.2 `GmiceTests` / `GmpeTests` — the seismology checkpoints

| # | Assertion | Tolerance |
|---|---|---|
| G1 | Worden inverse: MMI 5.0 → PGA = 60.8 cm/s² = **0.062 g**; PGV = **4.6 cm/s** | ±1 % |
| G2 | Worden inverse: MMI 8.0 → PGA = 396 cm/s² = **0.40 g**; PGV = **41 cm/s** | ±1 % |
| G3 | Worden forward/inverse round-trip for MMI 3…10 in 0.1 steps | max error < 0.02 MMI |
| G4 | Wald 1999 cross-check agrees with Worden 2012 within **15 %** across MMI V–IX | 15 % |
| G5 | Joyner–Boore: **M 7.0, d_jb = 15 km → PGA = 0.287 g** | ±2 % |
| G6 | That PGA through Worden forward → **MMI 7.5** | ±0.15 MMI |
| G7 | Bin edges: `pgaRangeInG` boundaries equal ShakeMap's %g set exactly `0.17/1.4/3.9/9.2/18/34/65/124` | exact |
| G8 | Site factor: Vs30 = 270 (class D) amplifies PGA by `exp(−0.60·ln(270/760))` = **1.83×** | ±1 % |

### 7.1.3 `AccelerogramTests`

| # | Assertion | Tolerance |
|---|---|---|
| A1 | Generated record hits the target PGA exactly after scaling | < 1e-9 |
| A2 | Same seed → byte-identical samples, across two processes | exact |
| A3 | Different seed → different samples, same PGA | exact |
| A4 | Computed PGV is within a **factor 2** of the Worden-inverse PGV for the target MMI, for MMI VI–IX × 3 soil classes | factor 2 |
| A5 | After baseline correction, residual velocity drift over the record < 1 cm/s and displacement drift < 2 cm | absolute |
| A6 | Clough–Penzien PSD → `S(0) == 0` (the high-pass filter is present); bare Kanai–Tajimi would give `S0` | exact |
| A7 | Envelope: `e(t)` is C⁰-continuous at t1 and t2 and `max e = 1.0` | 1e-6 |
| A8 | Significant duration `D_5–95` matches the Ledge fit within 20 % for M ∈ {5, 6, 7, 8} at R = 10 km | 20 % |
| A9 | Vertical component peak = 0.65 × horizontal peak, and its phase is uncorrelated (|ρ| < 0.15) | 0.15 |
| A10 | Bundled El Centro fixture parses to **Δt = 0.005 s after resample, PGA = 0.319 g ± 1 %, PGV = 33.4 cm/s ± 3 %** | as stated |

### 7.1.4 `FloorAmplificationTests`

| # | Assertion | Tolerance |
|---|---|---|
| F1 | `T_a` for a 3 m wood house = **0.111 s**; 6 m = 0.187 s; 12 m = 0.315 s; 60 m steel = **1.90 s** | ±1 % |
| F2 | `H_f` at the roof: 1-storey wood **3.5**; 3-storey wood 3.5; 6-storey concrete 3.29; 20-storey steel **2.57** | ±3 % |
| F3 | `H_f` is exactly **1.0** on the ground floor for every building type | exact |
| F4 | ASCE 7-16 cross-check `(1 + 2z/h)`: mid-height = 2.0, roof = 3.0 | exact |
| F5 | **`R_p` never appears in the simulation path** — a source-scanning test asserts `Rp`/`R_p` occurs only in `AnchorageSizing.swift` | exact |
| F6 | Floor SDOF cascade preserves `max|a_floor| == PGA·H_f` after rescale | 1e-6 |
| F7 | Support amplification: floor-level shelf 1.0; top shelf of a tall unanchored bookcase = 1.8 × 2.2 = **3.96** | ±1 % |

### 7.1.5 `RealityKitAgreementTests` — Track A vs Track B

Run headless with `FeatureFlags.stageReconciliation = false`, so raw engine agreement is measured. These are the tests that would catch a RealityKit behaviour change.

| # | Scenario | Assertion |
|---|---|---|
| R1 | 0.3 × 1.8 × 0.4 m, 60 kg, μ = 1.0, constant `a` | **No topple at 0.14 g; topples at 0.20 g** (brackets the analytic 0.1667 g) |
| R2 | Free-fall, 1 N on 1 kg, zero gravity, 2 s | `x = 2.01667 m` = `½at² + ½ah t` — confirms symplectic Euler at h = 1/60 |
| R3 | Hook fidelity | `WillSimulate` fires exactly `120` times in 2 s; a deliberate `SceneEvents.Update` variant produces the **2.017× error** and the test asserts we don't use it |
| R4 | Resting contact, 0.2 kg … 2000 kg on static floor, 2.5 s | Penetration ≤ 5 µm at every mass; zero position drift over the last 1 s |
| R5 | Minimum size | A 0.02 m cube rests with ≤ 5 µm penetration; a 0.001 m cube floats — asserts our 2 cm floor is necessary |
| R6 | Mass ratio 2500:1 at `(16,8)` | Sink > 20 mm (documents the problem); at `(255,255)` sink < 2 mm and jitter = 0 |
| R7 | Determinism | Same scene twice in-process → identical final transforms |
| R8 | Sliding agreement | Rectangular pulse, μ = 0.3: RealityKit slide within **15 %** of Track A's closed form |
| R9 | Damping audit | Every dynamic body in a built stage has `linearDamping == 0 && angularDamping == 0` |
| R10 | Static audit | Every wall and floor entity is `.static`; no kinematic bodies exist |
| R11 | Body count guard | A 40-object room produces ≤ 150 dynamic bodies (small items merged) |
| R12 | **Contract satisfaction (reconciler ON).** 8 canonical scenarios | Every `DisplayContract` satisfied; assist torque never saturates at `maxAssistFraction` for more than 15 % of steps |

Harness (`Tests/Physics/HeadlessSimulation.swift`): a never-windowed `ARView(frame: 32×32)` with `cameraMode = .nonAR`, a `PhysicsSimulationComponent` root, a `DidSimulate` subscription counting steps, and `advance(steps:)` pumping `RunLoop.current.run(mode:before:)`. **Assert on step counts, never wall-clock seconds.** `Thread.sleep` does not work; the run loop must be pumped.

**The 60 Hz wall-clock tax is real:** sim time cannot outrun wall time, so 12 scenarios × ~6 s each ≈ 90 s and cannot be parallelised inside one process. This is why numeric sweeps (P15's size effect, the §6.2 screening calibration over 500 pairs) go through **Track A only**, which runs 100–1000× real time and is trivially parallel.

### 7.1.6 `EnsembleTests`

| # | Assertion |
|---|---|
| E1 | Ensemble of 24 with `σ = 0` on every perturbation → all 24 realisations identical, `P_OT ∈ {0, 1}` |
| E2 | Realisation 0 is always the unperturbed run (bit-identical to `preview()`) |
| E3 | `P_OT` is monotone non-decreasing in target PGA across MMI V→X for a fixed object **in aggregate**, while individual realisations may flip (documents non-monotonicity) |
| E4 | Ensemble runtime for a 12-object room < 400 ms on the CI machine; a `#expect` with a generous 2 s ceiling to avoid flakes, plus a recorded metric |
| E5 | Reducing `ensembleSize` to 12 changes `P_OT` by < 0.15 for 90 % of the fixture corpus |

## 7.2 Understanding pipeline tests

### 7.2.1 `GeometryPassTests`

- Floor contact within 5 cm → `.freestandingFloor`; 0.9 m up with a wall behind → `.wallMounted`; on a 0.75 m table → `.onTopOfFurniture` with correct `hostID`.
- Every heuristic row of §5.2's table has one positive and one negative case.
- `distanceToSupportEdgeM` for an object centred on a 1.2 m-deep table = 0.6 − halfDepth, ±1 mm.
- Stacking: a TV on a dresser produces a combined `h_cm` moving `h/b` from **1.64 → 1.95** (the worked example), ±1 %.
- Objects < 2 cm are flagged `isTooSmallToSimulate` and merged.

### 7.2.2 `PriorDatabaseTests`

- Every `Archetype` case has a record. (`CaseIterable` iteration; missing → failure.)
- Every record's `rhoMin ≤ rhoEff ≤ rhoMax`, `massMin < massMax`, `comHeightFraction ∈ [0.2, 0.75]`, `restitutionEta ∈ [0.5, 1.0]`.
- Worked: `storage/shelf, 0.80 × 0.28 × 2.02` → **90.6 kg, range 68–127 kg** (±1 %).
- Flat-panel TV area model: a 1.10 × 0.65 m panel → **~10 kg** (±10 %); verified against 50″ sets at 11–14 kg.
- Water heater 50 gal → **250 kg** (full, always).
- Every `Archetype` maps to ≥ 1 mitigation ID that exists in `mitigations.json`.

### 7.2.3 `PropertyMergerTests` — including the adversarial corpus

The measured-real cases:

| # | Input | Expected |
|---|---|---|
| M1 | prior 90.6 (68–127), LLM 80 (60–120) conf 0.70 | **μ = 86.3 kg ± 0.5, range 66–106** |
| M2 | prior 90.6 (68–127), LLM 40 (35–45) conf 0.95 *(the gpt-4o failure)* | **μ ≈ 74 kg**, and specifically `μ > 70` — the weight cap must be doing its job |
| M3 | M2 **without** the σ floor and weight cap | μ ≈ 41.5 — asserted in a `_regressionOnly` test to document why the guards exist |

The adversarial corpus (`Tests/Fixtures/llm-adversarial/*.json`), each of which must **not** move the estimate outside `[0.4·prior.low, 2.5·prior.high]`:

| Case | Input | Expected |
|---|---|---|
| A1 | `mass_kg_estimate: 0.001` | clamped to `0.4 × low` |
| A2 | `mass_kg_estimate: 10000` | clamped to `2.5 × high` |
| A3 | Inverted range (`min: 200, max: 5`) | **prior returned unchanged** |
| A4 | Range ratio ≥ 20 (`5…500`) | **prior returned unchanged** |
| A5 | `confidence: 0.0` | prior returned (below the 0.35 gate) |
| A6 | `confidence: 1.0` with a wrong archetype | weight still capped at `2·w_prior` |
| A7 | `center_of_mass_height_fraction: 0.99` | clamped to `prior + 0.15`, then to ≤ 0.75 |
| A8 | `center_of_mass_height_fraction: 0.0` | clamped to `prior − 0.15`, then to ≥ 0.20 |
| A9 | `mounting: "wall_mounted"` on a floor-contact object | **geometry wins**; LLM value stored only in `evidence` |
| A10 | `material_secondary: ["metal", "none"]` | decode rejects the unknown enum member, whole response discarded, prior used |
| A11 | `tip_over_risk: "low"` on a Severe object | value never reaches `RiskAssessment`; disagreement counter incremented |
| A12 | NaN / Infinity in any numeric field | decode fails → prior |
| A13 | `object_id` echoing a **different** object's UUID | response rejected (identity check) |

### 7.2.4 `LLMClientTests`

Driven by a `FakeNetworkClient` replaying **recorded real responses** captured by `docs/research/test_final.py`.

- Parses the verified response envelope correctly, **finding the message by `type == "message"` and not by `output[0]`** (which is a `reasoning` item). A fixture with reasoning-first ordering is included.
- `status: "incomplete"` with `incomplete_details.reason == "max_output_tokens"` and no message → `LLMError.incomplete`, retried **once** with doubled budget, then prior.
- `429` with `Retry-After: 2` → honoured, max 2 retries, total added latency < 3.5 s (measured against an injected clock).
- `401` → cloud disabled for the session; a second object does **not** attempt a call.
- Concurrency: 12 requests with a cap of 8 → at most 8 in flight at any instant (asserted with an actor-tracked high-water mark).
- The face-detection guard: a crop with a detected face never reaches `NetworkClient`.
- The request body: `store == false`, `detail == "low"`, no `temperature` key, `model == "gpt-5-mini-2025-08-07"`, and the dimensions line present verbatim.

### 7.2.5 `LLMSchemaTests`

A schema-shape test asserting `additionalProperties == false`, that `required` contains **every** property key, that no enum contains a sentinel like `"none"`, and that the Swift `LLMObjectProperties` `CodingKeys` set is exactly the schema's property set. This catches the class of bug where someone adds a Swift field and forgets the schema (which would 400 in production).

## 7.3 Risk, persistence, and design-system tests

**`RiskScorerTests`** asserts the three worked examples of §6.7 to **±1 point**: bookcase → **90 / Severe**, TV → **47 / Moderate**, water heater → **27 raw, 55 after override / High**. Plus: every factor's scoring rule at its anchor points (5 J → 0, 50 J → 0.50, 500 J → 1.0; 5 kg → 0, 250 kg → 1.0); band boundaries at exactly 24/25, 49/50, 74/75; every modifier applied in the specified order (order matters — a test applies them in the wrong order and expects a different result, documenting the ordering); every hard override firing and being named in `overrideApplied`.

**`StrikeZoneTests`** uses three hand-built room fixtures: a bookcase 1.2 m from a bed (in zone), 2.5 m from a bed (out), and toppling into a 0.80 m doorway (egress `f4 = 1.0` because 0.80 < 0.815).

**`RoomStoreTests`** run entirely on `InMemoryFileSystemClient`: save/load round-trip preserves every field; an atomic save interrupted mid-write leaves the previous package intact; a corrupt `room.json` yields a "Damaged room" index entry and never throws out of `loadIndex()`; a corrupt `LibraryIndex.json` triggers rebuild-by-enumeration; deleting a room removes the whole package directory; `schemaVersion` 0 → 1 migration is applied and re-persisted.

**`DesignSystemLintTests`** enforce §2.9: no raw colours or system fonts outside `Tokens/`; a contrast sweep over every `(LFont.Style, foreground, background)` pair used in component previews asserting ≥ 4.5:1 (mechanically preventing `fearless` on light); every `LButton`/`LChip` preview rendering with `cornerRadius == height/2`; the Yuzu pixel budget < 6 % on non-celebration snapshots.

**Snapshot tests** cover every component in `DesignSystem/Components` at default and `.accessibility3` Dynamic Type, plus S-06 (empty / loaded / error), S-11 (running / AI-off), S-13 (each MMI selected), S-15 (hazards / no hazards / degraded), S-16 (full). One device size (iPhone 15 Pro, 393 × 852) on one pinned simulator OS. Snapshots are checked in; a diff fails the build.

## 7.4 Testing without a LiDAR device

This is a first-class requirement, not a workaround. **The entire pipeline downstream of capture is device-independent** because `CapturedRoom` is plain `Codable` — it decodes and round-trips in the Simulator with no hardware, no `RoomBuilder`, no LiDAR.

### 7.4.1 The fixture corpus

Captured once on real hardware and committed as JSON:

| Fixture | Contents | Exercises |
|---|---|---|
| `demo-bedroom.capturedroom.json` | 4 walls, 1 door, 1 window, bed, 2 nightstands, tall storage, dresser, TV on dresser | The archetypal Severe case; stacking; strike zone over a bed; egress |
| `demo-living.capturedroom.json` | Open plan, 2 sections, sofa, coffee table, TV unit, 2 tall storages, floor lamp | Sections, non-rectangular floor polygon, castors |
| `demo-studio.capturedroom.json` | Kitchen + living, fridge, stove, dishwasher, sink, storage, bed | Appliances, built-ins, secondary hazards |
| `degraded-scan.capturedroom.json` | Low-confidence surfaces, incomplete wall edges, 1 object | The quality-gate failure path |
| `pathological.capturedroom.json` | Zero objects, one curved wall, a 0.01 m object, a duplicate-UUID pair | Every defensive branch |

**Critical rule from the research:** archive the finished **`CapturedRoom`**, not just `CapturedRoomData`. Rehydrating `CapturedRoomData` requires `RoomBuilder`, which requires LiDAR and throws `deviceNotSupported` in the Simulator. `CapturedRoom` JSON has also proven far more durable across OS releases.

Fixtures are versioned with the `CapturedRoom.version` they were captured at, and a decode failure on an old fixture must produce a skipped test with a clear message — **never a crash**.

### 7.4.2 The replay path

Everything RoomPlan-shaped sits behind a `@MainActor` protocol (the isolation is required, not stylistic — a non-isolated protocol produces a Swift 6 conformance error because `RoomCaptureSession` is main-actor-bound and not `Sendable`):

```swift
// Core/Scanning/RoomScanning.swift
@MainActor
public protocol RoomScanning: AnyObject {
    var isAvailable: Bool { get }
    func start() throws
    func stop()
    var onLiveUpdate: ((CapturedRoom) -> Void)? { get set }
    var onInstruction: ((ScanInstruction) -> Void)? { get set }
    var onFinished: ((Result<CapturedRoom, any Error>) -> Void)? { get set }
    var onCrop: ((ObjectID, Data) -> Void)? { get set }
}

@MainActor
public func makeScanner(fixture: URL?) -> any RoomScanning {
    RoomCaptureSession.isSupported ? LiveRoomScanner() : ReplayRoomScanner(fixture: fixture!)
}
```

`ReplayRoomScanner` decodes the fixture and emits **a progressive sequence** — a partial room at 0.6 s intervals with objects added incrementally and instructions interleaved — so the Simulator exercises exactly the same code paths as a live scan, including the coaching HUD, the coverage bar, and the quality gate. Crops are replayed from bundled JPEGs.

`ObjectID` assignment is deterministic in replay (`UUID(uuidString:)` from a per-fixture table) so snapshot and physics fixtures stay stable.

### 7.4.3 What genuinely cannot be tested in the Simulator

| Capability | Simulator | Mitigation |
|---|---|---|
| `RoomCaptureSession.isSupported` | `false` | Replay path; one manual device smoke test per release |
| `RoomCaptureSession.run` | no-op | Replay |
| `RoomBuilder.capturedRoom(from:)` | throws | Never called in replay |
| `CapturedRoom.export(to:)` | **throws `deviceNotSupported`** | USDZ export is device-only; the test asserts the *error path* renders correctly, and export is verified on-device |
| ARSession / camera frames | absent | `ScanFramePump` is protocol-fronted; a fake emits recorded snapshots |
| RealityKit rendering | works on Apple Silicon | Physics tests never present a drawable (this sidesteps the known Xcode 16.x/iOS 18 simulator `ARView`-presentation crash class entirely) |

A **device smoke checklist** (10 minutes, per release, iPhone 15 Pro): scan a real room end-to-end; verify the coaching overlay appears; verify USDZ export succeeds; verify thermal warning at 4 min; verify haptics; verify the pre-flight calibration completes.

## 7.5 Driving the simulator via XcodeBuildMCP

### 7.5.1 Session setup (once per agent session)

```
session_show_defaults                 # MANDATORY before the first build/run/test
discover_projs                        # only if project/workspace is unset
session_set_defaults                  # project: Ledge.xcodeproj
                                      # scheme: Ledge
                                      # simulatorName: "iPhone 15 Pro"
                                      # (OS pinned by the CI image)
```

### 7.5.2 The loops

**Fast inner loop (pure `Core/` work — most of the build):**
```
build_sim                             # compile check, ~25 s incremental
test_sim  --testTarget LedgeTests --only "LedgeTests/RigidBlockSolverTests"
```
Filtering to one suite keeps the loop under 15 s. Never run the full suite in the inner loop — the RealityKit agreement tests alone cost 90 s of wall time that cannot be compressed.

**Feature loop (UI work):**
```
boot_sim
build_run_sim
screenshot                            # visual check
snapshot_ui                           # accessibility tree → assert labels/roles
```
`snapshot_ui` is the preferred assertion tool over `screenshot` for anything textual — it returns the element tree with `elementRef`s, so a check is "does a button labelled *Shake it* exist and is it enabled" rather than a pixel diff.

**Interaction loop (flow verification):**
```
snapshot_ui                → find elementRef for "Scan a room"
tap(elementRef)            → batch same-screen taps in one call
snapshot_ui                → assert the next screen
record_sim_video           → for S-14, capture the simulation for review
```

### 7.5.3 The eight XCUITest flows

| # | Flow | Assertions |
|---|---|---|
| U1 | First run → onboarding → sign in (anonymous) → permission primer → empty library | Each screen's title and primary CTA exist; the empty state renders |
| U2 | Demo room → building context (3 steps) → processing → viewer | The CTA is disabled until step 2 has a selection; processing completes; the viewer sheet is at `peek` |
| U3 | Viewer → configurator → select MMI VIII → shake → results | The selected row grows and gains a border; the run completes; the verdict card shows a hazard count |
| U4 | Results → tap the top hazard → object detail → all seven factors visible → add to plan | The factor points sum to `C × 100` ± 1 |
| U5 | Fix-it plan → tick every item → celebration → re-scored room | The room's band improves |
| U6 | Settings → turn on Smarter details → consent copy present → run again | With the network fake returning 401, the run still completes and the "Estimated" chip appears |
| U7 | Airplane mode → full flow | No error dialog anywhere; report renders |
| U8 | Dynamic Type `.accessibility3` + VoiceOver enabled → S-15 | No truncated hazard names; every badge has an accessibility label containing the band word and the score |

### 7.5.4 CI

```
clean → build_sim → test_sim (full) → get_coverage_report → get_file_coverage on Core/**
```
Gates: zero warnings in `Core/` (`SWIFT_TREAT_WARNINGS_AS_ERRORS` on the app target), coverage thresholds of §7.0, all snapshots matching, all eight UI flows green. The RealityKit agreement suite runs on every PR but is allowed one automatic retry (it is the only suite with any timing exposure).

**Simulator runs natively (arm64) only.** Rosetta/x86_64 simulator builds behave differently for graphics workloads and float contraction, and are forbidden in CI.

---

# 8. Build plan

## 8.0 How to read this

Each work package (WP) is **independently implementable by one engineer**, states exactly which files it creates, and declares the **interface contract** it publishes and the contracts it consumes. Packages compose without conflict because:

1. **No two packages create the same file.** Ever.
2. **Every cross-package dependency is a protocol or a `Codable` type declared in an earlier package.** An engineer implementing WP-09 writes against `VerdictEngine` and never opens `AnalyticVerdictEngine.swift`.
3. **WP-00 lands first and alone.** It creates every protocol and every model type as compiling declarations with `fatalError("unimplemented")` bodies where needed. After WP-00 merges, *everything else can start simultaneously* and the project always compiles.
4. Signatures in this document are **binding**. Changing one requires updating this spec in the same PR.

Wave structure:

```
WAVE 0  WP-00                                     (1 engineer, 1 day, blocks everything)
WAVE 1  WP-01 WP-02 WP-03 WP-04 WP-05 WP-06       (6 engineers, parallel)
WAVE 2  WP-07 WP-08 WP-09 WP-10 WP-11 WP-12       (6 engineers, parallel)
WAVE 3  WP-13 WP-14 WP-15 WP-16 WP-17             (5 engineers, parallel)
WAVE 4  WP-18 WP-19 WP-20                         (3 engineers, parallel)
```

---

## WP-00 — Foundations: project config, model types, protocol surface

**Owner:** tech lead. **Blocks:** everything. **Duration:** 1 day.

**Creates**
```
project.yml                                   (MODIFIED)
Ledge/Core/Model/Identifiers.swift
Ledge/Core/Model/ScannedRoom.swift
Ledge/Core/Model/ScannedObject.swift
Ledge/Core/Model/PhysicalProfile.swift
Ledge/Core/Model/BuildingContext.swift
Ledge/Core/Model/SimulationConfig.swift
Ledge/Core/Model/SimulationResult.swift
Ledge/Core/Model/RiskAssessment.swift
Ledge/Core/Model/Mitigation.swift
Ledge/Core/Model/UserProfile.swift
Ledge/Core/Physics/SimulationScenario.swift        (types only)
Ledge/Core/Services/Clock.swift
Ledge/Core/Services/FeatureFlags.swift
Ledge/Core/Services/NetworkClient.swift
Ledge/Core/Services/TelemetryStore.swift
Ledge/Core/Services/SettingsStore.swift
Ledge/App/LedgeEnvironment.swift
Ledge/App/CompositionRoot.swift                    (stubs returning fakes)
Ledge/App/AppRouter.swift
Tests/Support/Fakes.swift                          (a Fake* for every protocol)
Tests/Support/Fixtures.swift                       (fixture loading helpers)
```

**Delivers**
- `project.yml`: `deploymentTarget.iOS: "18.0"`, `SWIFT_VERSION: "6.0"`, `SWIFT_STRICT_CONCURRENCY: complete`, `SWIFT_TREAT_WARNINGS_AS_ERRORS: YES` on the app target, `SWIFT_UPCOMING_FEATURE_*` defaults, and the `Resources/Data` + `Resources/Fixtures` folder references.
- Every `Codable` type in §3.2 exactly as specified, with `Sendable`, `Equatable`, and hand-written `init(from:)` using `decodeIfPresent` + defaults for every non-optional field (so adding a field never needs a migration).
- Every protocol in §3.6 declared: `RoomStoring`, `AccountServicing`, `SettingsStoring`, `RoomScanning`, `ObjectUnderstanding`, `VerdictEngine`, `Stage3D`, `RiskScoring`, `MitigationCataloging`, `RecordLibrary`, `TelemetryRecording`, `ClockProviding`, `NetworkClient`, `FileSystemClient`, `KeychainClient`, `VisionClassifying`, `ObjectLLMClienting`.
- `LedgeEnvironment` + `EnvironmentValues.ledge` + `LedgeEnvironment.preview` wired to fakes.
- A `Fake*` for every protocol, deterministic, with injectable canned responses.

**Contract published:** all of §3.2 and §3.6. **Exit criteria:** `build_sim` green; `test_sim` runs 1 trivial test; `LedgeEnvironment.preview` constructs.

---

## WP-01 — Design system tokens

**Depends on:** WP-00. **Duration:** 2 days.

**Creates**
```
Ledge/DesignSystem/Tokens/Colors.swift
Ledge/DesignSystem/Tokens/Typography.swift
Ledge/DesignSystem/Tokens/Spacing.swift
Ledge/DesignSystem/Tokens/Radii.swift
Ledge/DesignSystem/Tokens/Elevation.swift
Ledge/DesignSystem/Tokens/Motion.swift
Ledge/DesignSystem/Tokens/Haptics.swift
Ledge/DesignSystem/Tokens/RiskBand+Style.swift
Tests/UI/DesignSystemLintTests.swift
.swiftlint.yml                                     (custom rules of §2.9)
```

**Contract published**
```swift
public enum LColor { /* §2.2.6 — every token */ }
public enum LFont  { public struct Style { … }; /* every role of §2.1.2 */ }
public enum LSpace { public static let s1…s11: CGFloat }
public enum LRadius { public static let xs, sm, md, lg, xl, xxl, full: CGFloat }
public enum LElevation { case e1, e2, e3, e4, e5, e6, e8, panel
    public func apply<V: View>(to: V) -> some View }
public enum LMotion { /* §2.6 */ }
public enum LHaptic { case light, rigid, success, warning, selection
    public static func fire(_ h: LHaptic) }
public extension View {
    func lStyle(_ s: LFont.Style, color: Color? = nil) -> some View
    func lElevation(_ e: LElevation) -> some View
    func lPressable(scale: CGFloat = 0.97) -> some View
}
public extension Color { init(hex: UInt32, alpha: Double = 1) }
public extension RiskBand { var ink: Color; var surface: Color; var glyph: String; var label: String }
```

**Exit criteria:** all lint tests pass; a token gallery preview renders every colour, every type style, every elevation.

---

## WP-02 — Design system components

**Depends on:** WP-01. **Duration:** 5 days. *(Largest UI package; can be split at the file boundary between two engineers with zero conflict.)*

**Creates** every file under `Ledge/DesignSystem/Components/` listed in §3.1, plus `Ledge/DesignSystem/Previews/`, plus `Tests/UI/SnapshotTests+Components.swift`.

**Contract published** — the exact initialisers of §2.7:
```swift
public struct LButton: View { init(_ title: String, icon: String? = nil,
    variant: Variant = .primary, size: Size = .large, isLoading: Bool = false,
    fullWidth: Bool = true, action: @escaping () -> Void) }
public struct LIconButton: View { init(_ systemName: String, diameter: CGFloat = 48,
    style: Style = .floating, action: @escaping () -> Void) }
public struct LCard<C: View>: View { init(fill: Fill = .surface, padding: CGFloat = 16,
    isSelected: Bool = false, @ViewBuilder content: () -> C) }
public struct LRow<Leading: View, Trailing: View>: View { init(title: String,
    subtitle: String? = nil, height: Height = .single,
    @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) }
public struct LSheet<H: View, C: View, F: View>: View { init(detent: Binding<Detent>,
    allowed: Set<Detent>, onHeightChange: @escaping (CGFloat) -> Void,
    @ViewBuilder header: () -> H, @ViewBuilder content: () -> C, @ViewBuilder footer: () -> F) }
public struct LSelectRow<Leading: View>: View { init(title: String, subtitle: String,
    isSelected: Bool, @ViewBuilder leading: () -> Leading, onTap: @escaping () -> Void) }
public struct RiskBadge: View { init(_ band: RiskBand, score: Int? = nil, size: Size = .medium) }
public struct LChip: View { init(_ title: String, icon: String? = nil,
    isSelected: Bool = false, style: Style = .outline, onTap: (() -> Void)? = nil) }
public struct LSegmented<T: Hashable>: View { init(selection: Binding<T>,
    options: [(value: T, label: String)]) }
public struct LTextField: View { init(_ label: String, text: Binding<String>,
    error: String? = nil, keyboard: UIKeyboardType = .default) }
public struct LStepper: View { init(value: Binding<Int>, range: ClosedRange<Int>, label: String) }
public struct LSlider: View { init(value: Binding<Double>, range: ClosedRange<Double>,
    step: Double, format: (Double) -> String) }
public struct LSwitch: View { init(isOn: Binding<Bool>) }
public struct LIntensityRing: View { init(mmi: Int, diameter: CGFloat = 44, isActive: Bool = false) }
public struct LStatRow: View { init(label: String, value: String,
    badge: String? = nil, detail: (() -> AnyView)? = nil) }
public struct LDisclosure<C: View>: View { init(title: String, @ViewBuilder content: () -> C) }
public struct LProgressRing: View { init(progress: Double, diameter: CGFloat, color: Color) }
public struct LEmptyState: View { init(illustration: String, title: String,
    message: String, action: (label: String, handler: () -> Void)? = nil) }
public struct LErrorState: View { init(title: String, message: String,
    retry: @escaping () -> Void) }
public struct LSkeleton: View { init(width: CGFloat?, height: CGFloat, radius: CGFloat) }
public struct LToast: View { init(_ message: String, icon: String? = nil) }
public struct LDialog<C: View>: View { init(title: String, message: String,
    primary: (String, () -> Void), secondary: (String, () -> Void)?) }
public struct LStepperList: View { init(steps: [StepItem], activeIndex: Int) }
```

**Exit criteria:** every component has a `#Preview` at default and `.accessibility3` Dynamic Type; snapshot tests committed; `LSheet` drag physics match §2.6 (a gesture test asserts 1:1 tracking and velocity-projected snapping).

---

## WP-03 — Seismic core completion

**Depends on:** WP-00. **Duration:** 4 days. *(Extends existing files; the only package that touches them.)*

**Creates / modifies**
```
Ledge/Core/Seismic/GroundMotion.swift              (EXISTS — extend)
Ledge/Core/Seismic/IntensityScale.swift            (EXISTS — extend)
Ledge/Core/Seismic/AccelerogramSynthesizer.swift   (EXISTS — extend)
Ledge/Core/Seismic/RigidBlockSolver.swift          (EXISTS — extend)
Ledge/Core/Seismic/FloorAmplification.swift        (NEW)
Ledge/Core/Seismic/RecordLibrary.swift             (NEW)
Ledge/Core/Seismic/Butterworth.swift               (NEW)
Ledge/Resources/Data/records/*.json                (NEW — 3 records)
Tests/Seismic/GmiceTests.swift
Tests/Seismic/AccelerogramTests.swift
Tests/Seismic/FloorAmplificationTests.swift
Tests/Seismic/RigidBlockSolverTests.swift          (EXISTS — extend to P1…P24)
```

**Work**
- Add `Butterworth` 4th-order zero-phase high-pass; wire into `AccelerogramSynthesizer` step 5 (§4.2.4), plus the mean-removal / velocity-detrend / re-differentiate chain and the PGV verification check.
- Add the vertical component with an independent phase seed and `ω_g × 1.5`.
- Extend `RigidBlockSolver` to accept `verticalAcceleration` and to implement the full Ishiyama modes 0/1/2/6 with bisection event detection, plus `.fellOffSupport` and `.restrained`.
- `FloorAmplification` per §4.3 including the SDOF cascade.
- `RecordLibrary` loading and resampling the three bundled records; refuses scale factors > 3.0.

**Contract published**
```swift
public struct RigidBlockSolver {
    public func solve(block: Block, motion: GroundMotion, substeps: Int = 8) -> Result
}
extension RigidBlockSolver.Block {
    public var alpha, pivotRadius, frequencyParameter, restitution: Double
    public var rockingThresholdInG, slidingThresholdInG: Double
    public var minimumOverturningVelocity: Double        // Δv_min, §4.6.1
    public func dominantMode() -> RigidBlockSolver.Behaviour
}
public struct FloorAmplification: Sendable {
    public static func fundamentalPeriod(_ ctx: BuildingContext) -> Double
    public static func hF(_ ctx: BuildingContext) -> Double
    public static func asce716Factor(_ ctx: BuildingContext) -> Double
    public static func floorMotion(ground: GroundMotion, context: BuildingContext) -> GroundMotion
    public static func supportAmplification(hostArchetype: Archetype?, hostIsAnchored: Bool,
                                            hostHeightM: Double, supportHeightM: Double) -> Double
}
public protocol RecordLibrary: Sendable {
    func motion(_ source: SimulationConfig.MotionSource,
                scaledToPGAInG: Double, dt: Double) throws -> GroundMotion
}
public enum AnchorageSizing {
    public static func designForceN(massKg: Double, context: BuildingContext,
                                    sdsG: Double, rp: Double = 1.5, ip: Double = 1.0) -> Double
}
```

**Exit criteria:** every assertion P1–P24, G1–G8, A1–A10, F1–F7 of §7.1 passes.

---

## WP-04 — Persistence

**Depends on:** WP-00. **Duration:** 3 days.

**Creates**
```
Ledge/Core/Persistence/RoomStore.swift
Ledge/Core/Persistence/RoomPackage.swift
Ledge/Core/Persistence/FileSystemClient.swift
Ledge/Core/Persistence/LibraryIndex.swift
Ledge/Core/Persistence/Migrations.swift
Tests/Persistence/RoomStoreTests.swift
Tests/Persistence/MigrationTests.swift
Tests/Support/InMemoryFileSystemClient.swift
```

**Contract published:** `RoomStoring` (implemented as `actor RoomStore`), `FileSystemClient` + `LiveFileSystemClient` + `InMemoryFileSystemClient`, `RoomIndexEntry`, `RoomPackage` (path helpers), `Migrations.migrate(_:from:) throws -> Data`.

**Exit criteria:** atomicity test (interrupted write leaves the old package intact); corruption-recovery tests; 100 % of `RoomStoreTests` on the in-memory FS with zero disk I/O.

---

## WP-05 — Account layer + AI proxy

**Depends on:** WP-00. **Duration:** 3 days (app) + 0.5 day (Worker).

**Creates**
```
Ledge/Core/Account/AccountService.swift
Ledge/Core/Account/AppleAuthClient.swift
Ledge/Core/Account/KeychainClient.swift
Ledge/Core/Persistence/CloudSync.swift
proxy/wrangler.toml
proxy/src/index.ts
Tests/Account/AccountServiceTests.swift
```

**Contract published:** `AccountServicing`, `AppleCredential`, `KeychainClient` + `LiveKeychainClient` + `InMemoryKeychainClient`, `CloudSyncing` (`func push(_ room: ScannedRoom) async throws`, `func pull() async throws -> [RoomID: Date]`).

**Exit criteria:** anonymous → Apple upgrade preserves the local library; credential revocation downgrades cleanly; `serviceToken()` refreshes without a UI prompt; the Worker verifies a real Apple JWT against the cached JWKS and rate-limits per `sub`.

---

## WP-06 — Scanning

**Depends on:** WP-00. **Duration:** 5 days.

**Creates**
```
Ledge/Core/Scanning/RoomScanning.swift
Ledge/Core/Scanning/LiveRoomScanner.swift
Ledge/Core/Scanning/ReplayRoomScanner.swift
Ledge/Core/Scanning/ScanFramePump.swift
Ledge/Core/Scanning/RoomGeometry.swift
Ledge/Core/Scanning/ScanQualityGate.swift
Ledge/Core/Scanning/CropStore.swift
Ledge/Resources/Fixtures/*.capturedroom.json       (5 fixtures)
Ledge/Resources/Fixtures/crops/*.jpg
Tests/Scanning/RoomGeometryTests.swift
Tests/Scanning/ScanQualityGateTests.swift
Tests/Scanning/ReplayScannerTests.swift
```

**Contract published**
```swift
@MainActor public protocol RoomScanning: AnyObject { /* §7.4.2 */ }
@MainActor public func makeScanner(fixture: URL?) -> any RoomScanning

public enum ScanInstruction: String, Sendable, CaseIterable {
    case normal, moveCloseToWall, moveAwayFromWall, slowDown, turnOnLight, lowTexture, unknown
    public var copy: String; public var glyph: String
}

/// The ONLY place RoomPlan types cross into the domain model.
public enum RoomGeometry {
    public static func snapshot(from room: CapturedRoom) -> RoomGeometrySnapshot
    public static func objects(from room: CapturedRoom,
                               idMap: inout [UUID: ObjectID]) -> [ScannedObject]
    public static func floorY(of room: CapturedRoom) -> Float
    public static func canonicalYaw(of room: CapturedRoom) -> Float
    public static func worldPolygon(of surface: CapturedRoom.Surface) -> [simd_float3]
    public static func corners(of surface: CapturedRoom.Surface) -> [simd_float3]
}

public struct ScanQualityGate: Sendable {
    public struct Report: Sendable, Equatable {
        public var checks: [Check]; public var passes: Bool
        public struct Check: Sendable, Equatable {
            public var id: String; public var title: String
            public var passed: Bool; public var failureCopy: String?
        }
    }
    public func evaluate(_ snapshot: RoomGeometrySnapshot,
                         objects: [ScannedObject], duration: Double) -> Report
}

public protocol CropStoring: Sendable {
    func store(_ jpeg: Data, for id: ObjectID, in room: RoomID) async throws
    func load(for id: ObjectID, in room: RoomID) async throws -> Data?
}
```

**Critical implementation notes** (all from the RoomPlan research, all bite):
- Use the iOS 17 `RoomCaptureView(frame:arSession:)` initialiser with **our own** `ARSession`.
- Never set `arSession.delegate` — poll `currentFrame` on a `CADisplayLink` and **deep-copy the pixel buffer** every time.
- `transform` is **centred**; `dimensions` are **full extents**; walls have **zero thickness**; the floor is at **negative Y**.
- `Surface.Category.door` carries `isOpen:` — match with `case .door(let isOpen)`.
- `Confidence` is not `Comparable` — map to `Int`.
- **`@unknown default` on every RoomPlan enum switch** — hard error otherwise.
- `stop(pauseARSession: false)`.
- `RoomCaptureViewDelegate` inherits `NSCoding` → the conformer must be an `NSObject`.
- Persist **both** `CapturedRoom` (working record + fixture) and `CapturedRoomData` (negative).

**Exit criteria:** replay produces an identical `RoomGeometrySnapshot` to the fixture's recorded expectation; the quality gate's four checks each have a passing and a failing fixture; the crop pipeline emits ≤ 60 KB JPEGs with no EXIF.

---

## WP-07 — Object understanding: geometry + prior

**Depends on:** WP-00, WP-06 (types only). **Duration:** 4 days.

**Creates**
```
Ledge/Core/Understanding/GeometryPass.swift
Ledge/Core/Understanding/PriorDatabase.swift
Ledge/Resources/Data/priors.json
Tests/Understanding/GeometryPassTests.swift
Tests/Understanding/PriorDatabaseTests.swift
```

**Contract published**
```swift
public struct GeometryPass: Sendable { public struct Output { … }
    public func run(object: ScannedObject, in room: RoomGeometrySnapshot,
                    siblings: [ScannedObject]) -> Output }

public protocol PriorProviding: Sendable {
    func record(for archetype: Archetype) -> ArchetypePrior
    func archetype(forRoomPlan c: RoomPlanCategory,
                   attributes: [RoomPlanAttribute],
                   visionLabels: [LabeledConfidence],
                   geometryShortlist: [Archetype]) -> Archetype
    func massEstimate(archetype: Archetype, dimensions: SIMD3<Float>) -> PropertyMerger.MassEstimate
    func friction(footing: Footing, finish: BuildingContext.FloorFinish) -> (staticMu: Double, kineticMu: Double)
}
public struct ArchetypePrior: Codable, Sendable, Equatable { /* the priors.json record of §5.6.1 */ }
public enum Footing: String, Codable, Sendable, CaseIterable {
    case wood, rubber, applianceFoot, feltGlide, ptfeGlide, castors, ceramicGlass, paper
}
public struct PriorDatabase: PriorProviding { public init(bundle: Bundle = .main) throws }
```

**Exit criteria:** every `Archetype` has a record; the three worked mass examples of §7.2.2 match; the friction matrix of §4.5 is complete for every (footing, finish) pair.

---

## WP-08 — Object understanding: vision + LLM + merge

**Depends on:** WP-00, WP-07. **Duration:** 5 days.

**Creates**
```
Ledge/Core/Understanding/VisionPass.swift
Ledge/Core/Understanding/ObjectLLMClient.swift
Ledge/Core/Understanding/PropertyMerger.swift
Ledge/Core/Understanding/ObjectProfileBuilder.swift
Tests/Understanding/PropertyMergerTests.swift
Tests/Understanding/AdversarialLLMTests.swift
Tests/Understanding/LLMClientTests.swift
Tests/Understanding/LLMSchemaTests.swift
Tests/Fixtures/llm-responses/*.json
Tests/Fixtures/llm-adversarial/*.json
```

**Contract published:** `VisionClassifying` + `LiveVisionPass`, `ObjectLLMClienting` + `LiveObjectLLMClient(network:tokenProvider:)`, `PropertyMerger`, `ObjectUnderstanding` + `LiveObjectProfileBuilder(geometry:vision:priors:llm:merger:flags:)`, `LLMObjectRequest`, `LLMObjectProperties`, `LLMError`, `UnderstandingProgress`.

**Exit criteria:** every case in §7.2.3's adversarial table passes; M1/M2/M3 match to ±0.5 kg; the concurrency cap holds at 8; the face guard is proven by a test where `NetworkClient` is never called.

---

## WP-09 — Analytic verdict engine

**Depends on:** WP-00, WP-03. **Duration:** 4 days.

**Creates**
```
Ledge/Core/Physics/SimulationScenario.swift        (extends WP-00's types)
Ledge/Core/Physics/AnalyticVerdictEngine.swift
Ledge/Core/Physics/EnsembleRunner.swift
Ledge/Core/Physics/ScenarioBuilder.swift
Tests/Physics/AnalyticVerdictEngineTests.swift
Tests/Physics/EnsembleTests.swift
Tests/Physics/ScenarioBuilderTests.swift
```

**Contract published**
```swift
public enum ScenarioBuilder {
    /// The single place a ScannedRoom + config becomes physics input.
    public static func build(room: ScannedRoom, config: SimulationConfig,
                             priors: any PriorProviding) throws -> SimulationScenario
}
public struct EnsembleRunner: Sendable {
    public init(solver: RigidBlockSolver = .init())
    public func run(_ body: BodySpec, motion: GroundMotion, config: SimulationConfig)
        -> EnsembleOutcome
}
public struct EnsembleOutcome: Sendable, Equatable {
    public var probabilityOverturn, probabilityFallOff, probabilitySlideFar: Double
    public var anchorDemandCapacityRatio: Double?
    public var medianSlideNetM, medianSlidePathM, medianTipRatio, medianImpactEnergyJ: Double
    public var timeOfFailureS: Double?
    public var impactCount: Int
    public var falloverReachM: Double
    public var likelihood: Double                       // L
    public var realisationZero: RigidBlockSolver.Result
    /// 100 Hz (θ, x) history of realisation 0, for the DisplayContract.
    public var referenceTrack: [ReferenceSample]
}
public struct ReferenceSample: Codable, Sendable, Equatable {
    public var t: Double; public var theta: Double; public var x: Double
}
public struct AnalyticVerdictEngine: VerdictEngine {
    public init(risk: any RiskScoring, ensemble: EnsembleRunner = .init(),
                amplification: FloorAmplification.Type = FloorAmplification.self)
}
```

**Exit criteria:** E1–E5 pass; a 12-object room completes in < 2 s in CI; `contentHash` stability test; the "mutate a `BodySpec` field, both tracks change" test from §4.7.6 guarantee 1 (the Track B half is stubbed until WP-10 and then re-enabled).

---

## WP-10 — RealityKit stage + reconciler

**Depends on:** WP-00, WP-09. **Duration:** 6 days.

**Creates**
```
Ledge/Core/Stage3D/RealityStage.swift
Ledge/Core/Stage3D/BaseExcitationDriver.swift
Ledge/Core/Stage3D/OutcomeReconciler.swift
Ledge/Core/Stage3D/StageCalibration.swift
Ledge/Core/Stage3D/SceneMaterials.swift
Ledge/Features/Stage/RoomSceneBuilder.swift
Ledge/Features/Stage/StageView.swift
Ledge/Features/Stage/StageDirector.swift
Tests/Physics/HeadlessSimulation.swift
Tests/Physics/RealityKitAgreementTests.swift
Tools/PhysicsProbes/                                (the 9 research probe programs, committed)
```

**Contract published:** `Stage3D` (§4.7.6), `StageEvent`, `BaseExcitationDriver`, `OutcomeReconciler(contracts:gains:)`, `StageCalibration.calibrate() async -> Double`, `RoomSceneBuilder.build(scenario:room:) async throws -> (root: Entity, bodies: [ObjectID: ModelEntity])`, `StageDirector` (the automatic camera).

**Non-negotiables, each covered by a test:** `WillSimulate` only; `.static` floor and walls; `linearDamping == angularDamping == 0`; d'Alembert forces; vertical folded into gravity; bodies sorted by UUID string on insert; ≤ 150 dynamic bodies; no dimension < 2 cm; `(255,255)` iterations only on high-mass-ratio sub-islands; assist capped at 35 %.

**Exit criteria:** R1–R12 pass.

---

## WP-11 — Risk scoring + mitigation catalogue

**Depends on:** WP-00, WP-09 (`EnsembleOutcome` only). **Duration:** 4 days.

**Creates**
```
Ledge/Core/Risk/RiskScorer.swift
Ledge/Core/Risk/StrikeZone.swift
Ledge/Core/Risk/MitigationCatalog.swift
Ledge/Core/Risk/AnchorageSizing.swift
Ledge/Resources/Data/mitigations.json
Ledge/Resources/Data/sources.json
Tests/Risk/RiskScorerTests.swift
Tests/Risk/StrikeZoneTests.swift
Tests/Risk/MitigationCatalogTests.swift
```

**Contract published:** `RiskScoring` + `LedgeRiskScorer(mitigations:)`, `RiskContext`, `MitigationCataloging` + `MitigationCatalog(bundle:)`, `StrikeZone.evaluate(object:in:siblings:) -> StrikeZoneResult`, `AnchorageSizing`.

**Exit criteria:** the three worked examples of §6.7 to ±1 point; every factor anchor point; every band boundary; every modifier and override; every archetype maps to ≥ 1 existing mitigation.

---

## WP-12 — App shell, routing, onboarding, account, permissions

**Depends on:** WP-01, WP-02, WP-05. **Duration:** 4 days.

**Creates**
```
Ledge/App/LedgeApp.swift                           (REPLACES the scaffold)
Ledge/App/RootView.swift
Ledge/Features/Onboarding/*                        (S-02)
Ledge/Features/Account/*                           (S-03, S-04)
Ledge/Features/Permissions/*                       (S-05)
Ledge/Resources/Assets.xcassets/Illustrations/*
Tests/UI/SnapshotTests+Onboarding.swift
```

**Contract published**
```swift
@Observable @MainActor public final class AppRouter {
    public enum Root: Hashable { case onboarding, signIn, permissions, main }
    public enum Tab: Hashable { case rooms, settings }
    public var root: Root
    public var tab: Tab
    public var roomsPath: [RoomsDestination]
    public enum RoomsDestination: Hashable {
        case buildingContext, scan(BuildingContext), review, processing(RoomID),
             stage(RoomID), objectDetail(RoomID, ObjectID), fixItPlan(RoomID)
    }
    public func showRoom(_ id: RoomID)
    public func popToRoot()
}
```

**Exit criteria:** U1 passes; cold-start routing correct for all four first-run permutations.

---

## WP-13 — Library + scan setup

**Depends on:** WP-02, WP-04, WP-12. **Duration:** 4 days.

**Creates** `Ledge/Features/Library/*` (S-06, S-18), `Ledge/Features/ScanSetup/*` (S-07), `Tests/UI/SnapshotTests+Library.swift`.

**Contract published**
```swift
@Observable @MainActor public final class LibraryModel {
    public init(env: LedgeEnvironment)
    public enum State { case loading, loaded([RoomIndexEntry]), empty, failed(String) }
    public private(set) var state: State
    public func load() async
    public func delete(_ id: RoomID) async
    public func rename(_ id: RoomID, to name: String) async
}
@Observable @MainActor public final class BuildingContextModel {
    public init(env: LedgeEnvironment)
    public var context: BuildingContext
    public var step: Int
    public var canAdvance: Bool
    public func advance() -> BuildingContext?
}
```

**Exit criteria:** all three S-06 states snapshot-tested; the recovery path renders a "Damaged room" row.

---

## WP-14 — Scan UI

**Depends on:** WP-02, WP-06, WP-13. **Duration:** 5 days.

**Creates** `Ledge/Features/Scan/*` (S-08, S-09, S-10).

**Contract published**
```swift
@Observable @MainActor public final class ScanModel {
    public init(env: LedgeEnvironment, context: BuildingContext)
    public enum Phase { case preparing, scanning, finishing, review(ScanQualityGate.Report), failed(String) }
    public private(set) var phase: Phase
    public private(set) var instruction: ScanInstruction
    public private(set) var coverage: Coverage        // walls/floor/openings/objects fractions
    public private(set) var objectCount: Int
    public private(set) var elapsed: TimeInterval
    public var canFinish: Bool
    public func start() async
    public func finish() async
    public func accept() async -> RoomID?             // persists and returns the new room
    public func rescan()
}
public struct RoomCaptureRepresentable: UIViewRepresentable { … }   // wraps LiveRoomScanner's view
```

**Exit criteria:** runs end-to-end in the Simulator on the replay path; every `CaptureError` maps to its specified takeover; U2 passes.

---

## WP-15 — Processing screen

**Depends on:** WP-02, WP-07, WP-08, WP-09, WP-11. **Duration:** 3 days.

**Creates** `Ledge/Features/Processing/*` (S-11), `Tests/UI/SnapshotTests+Processing.swift`.

**Contract published**
```swift
@Observable @MainActor public final class ProcessingModel {
    public init(env: LedgeEnvironment, roomID: RoomID)
    public struct Step: Identifiable { public var id: Int; public var title: String
                                       public var detail: String; public var state: State
                                       public enum State { case pending, active, done } }
    public private(set) var steps: [Step]
    public private(set) var aiEnabled: Bool
    public private(set) var canSkipAI: Bool
    public func run() async throws -> RoomID
    public func skipAI()
}
```

Orchestrates: `ObjectUnderstanding.buildProfiles` → persist profiles → `ScenarioBuilder.build` → `VerdictEngine.run` with `config = settings.defaultConfig` → persist the run. Presents the AI consent sheet on first use.

**Exit criteria:** the AI-off path renders without an error state; skip-AI cancels in-flight tasks within 200 ms.

---

## WP-16 — Viewer + configurator

**Depends on:** WP-02, WP-09, WP-10, WP-13. **Duration:** 5 days.

**Creates** `Ledge/Features/Viewer/*` (S-12), `Ledge/Features/Configurator/*` (S-13).

**Contract published**
```swift
@Observable @MainActor public final class StageModel {
    public init(env: LedgeEnvironment, roomID: RoomID)
    public enum Mode { case idle, configuring, running, results }
    public var mode: Mode
    public var sheetDetent: LSheet.Detent
    public var selectedObject: ObjectID?
    public private(set) var room: ScannedRoom?
    public private(set) var scenario: SimulationScenario?
    public private(set) var result: SimulationResult?
    public func load() async
    public func configure(_ config: SimulationConfig) async     // builds scenario + runs Track A
    public func startSimulation() async
    /// Continuously fed by LSheet.onHeightChange so the camera keeps its subject framed.
    public func sheetHeightChanged(_ h: CGFloat)
}
@Observable @MainActor public final class ConfiguratorModel {
    public init(env: LedgeEnvironment, room: ScannedRoom)
    public var config: SimulationConfig
    public var mode: InputMode                     // .intensity | .magnitude
    public var magnitude: Double; public var distanceKm: Double
    public private(set) var derivedPGAInG: Double
    public private(set) var derivedMMI: Double
    public private(set) var floorAmplification: Double
    public func reroll()
}
```

**Exit criteria:** U3 passes; the `LSelectRow` grow/overhang animation matches spec; the live readout recomputes in < 80 ms.

---

## WP-17 — Simulation overlay

**Depends on:** WP-02, WP-10, WP-16. **Duration:** 4 days.

**Creates** `Ledge/Features/Simulation/*` (S-14).

**Contract published**
```swift
@Observable @MainActor public final class SimulationModel {
    public init(env: LedgeEnvironment, stage: any Stage3D,
                result: SimulationResult, scenario: SimulationScenario)
    public enum Phase { case countdown(Int), running, paused, finished }
    public private(set) var phase: Phase
    public private(set) var time: Double
    public var rate: Double                          // 0.25 / 0.5 / 1.0
    public private(set) var currentPGAInG: Double     // read from the ACCELEROGRAM, not the engine
    public private(set) var failures: [(ObjectID, Double)]
    public private(set) var stageDivergence: Bool
    public var autoCamera: Bool
    public func play(); public func pause(); public func seek(to: Double); public func replay()
}
```

Haptics per §1.4 S-14. The impact ticker fires from Track A's timeline, never from `CollisionEvents`.

**Exit criteria:** the transport bar's scrub, rate control and replay work; Reduce Motion path verified; `record_sim_video` capture reviewed.

---

## WP-18 — Results + object detail

**Depends on:** WP-02, WP-11, WP-16. **Duration:** 5 days.

**Creates** `Ledge/Features/Results/*` (S-15), `Ledge/Features/ObjectDetail/*` (S-16).

**Contract published**
```swift
@Observable @MainActor public final class ResultsModel {
    public init(env: LedgeEnvironment, roomID: RoomID, result: SimulationResult)
    public private(set) var hazards: [ObjectOutcome]        // sorted by score desc
    public private(set) var safe: [ObjectOutcome]
    public private(set) var summary: RunSummary
    public var showSafe: Bool
    public func refineWithAI() async                        // the deferred-cloud path
}
@Observable @MainActor public final class ObjectDetailModel {
    public init(env: LedgeEnvironment, roomID: RoomID, objectID: ObjectID,
                result: SimulationResult, scenario: SimulationScenario)
    public private(set) var outcome: ObjectOutcome
    public private(set) var object: ScannedObject
    public private(set) var mitigations: [Mitigation]
    public private(set) var projectedScores: [String: Int]   // mitigationID → score after the fix
    public private(set) var beforeImage: UIImage?
    public private(set) var afterImage: UIImage?
    public func loadProjections() async                      // calls VerdictEngine.rescore
    public func addToPlan(_ mitigationID: String) async
    public func markAnchored(_ isAnchored: Bool) async       // re-runs the room
}
```

**Exit criteria:** U4 passes; factor points sum to `C × 100` ± 1; every "Why" row's disclosure shows the formula, inputs and citation.

---

## WP-19 — Fix-it plan, settings, method, share

**Depends on:** WP-02, WP-11, WP-18. **Duration:** 5 days.

**Creates** `Ledge/Features/FixItPlan/*` (S-17), `Ledge/Features/Settings/*` (S-19, S-20), `Ledge/Features/Share/*` (S-21).

**Contract published**
```swift
@Observable @MainActor public final class FixItPlanModel {
    public init(env: LedgeEnvironment, roomID: RoomID)
    public private(set) var entries: [PlanEntryViewData]
    public private(set) var totalMinutes: Int
    public private(set) var totalCostUSD: Double
    public private(set) var shoppingList: [HardwareItem]
    public var completionFraction: Double
    public func toggle(_ entryID: UUID) async
}
@Observable @MainActor public final class SettingsModel { … }
public enum ShareCardRenderer {
    public static func render(room: ScannedRoom, result: SimulationResult) async -> UIImage
}
public protocol Exporting: Sendable {
    func exportUSDZ(_ id: RoomID) async throws -> URL      // device-only; throws in Simulator
    func exportPDF(_ id: RoomID, run: RunID) async throws -> URL
    func exportJSON(_ id: RoomID) async throws -> URL
}
```

**Exit criteria:** U5 passes; S-20 renders every section with working footnote links; USDZ export's Simulator error path is handled gracefully.

---

## WP-20 — Integration, polish, CI

**Depends on:** all. **Duration:** 4 days.

**Creates**
```
.github/workflows/ci.yml
Tests/UI/FlowTests.swift                           (U1…U8)
Tests/Integration/EndToEndTests.swift
docs/RELEASE-CHECKLIST.md
```

**Work:** wire `CompositionRoot.live()` to real implementations; end-to-end tests over each fixture room asserting a plausible non-empty report; the device smoke checklist; performance passes (60 fps on the stage with 40 objects on an iPhone 15 Pro; < 90 s of app time for the full flow); accessibility audit; App Store metadata; the licences screen with the OFL and CC-BY attributions.

**Exit criteria:** all §7 gates green; U1–U8 pass; coverage thresholds met.

---

## 8.1 Critical-path summary

```
WP-00 ─┬─ WP-03 ─── WP-09 ─┬─ WP-10 ─┬─ WP-16 ── WP-17 ─┬─ WP-18 ── WP-19 ── WP-20
       │                    │         │                  │
       ├─ WP-07 ── WP-08 ───┤         └── WP-15 ─────────┤
       ├─ WP-04 ── WP-13 ───┴─ WP-14 ────────────────────┤
       ├─ WP-05 ── WP-12 ────────────────────────────────┤
       ├─ WP-06 ─────────────────────────────────────────┤
       └─ WP-01 ── WP-02 ────────────────────────────────┘
```

Longest chain: **WP-00 → WP-03 → WP-09 → WP-10 → WP-16 → WP-17 → WP-18 → WP-19 → WP-20 ≈ 38 engineer-days serial**, ≈ **3 calendar weeks with 6 engineers**.

## 8.2 Rules that keep parallel work compiling

1. **Never edit a file another WP owns.** If you need a change there, open a PR against that WP's owner or add an extension in your own file.
2. **Extensions go in your own package's files**, named `<Type>+<WP>.swift`.
3. **`priors.json`, `mitigations.json` and `sources.json` have exactly one owner each** (WP-07, WP-11, WP-11). Additions are PRs to those owners.
4. **Protocol changes require a spec change in the same PR.** The signatures above are the contract.
5. **Every WP lands with its tests green.** No "tests to follow".
6. **`Core/` never imports SwiftUI.** A CI grep enforces it. `Core/Stage3D/` may import RealityKit; nothing else in `Core/` may.
7. **Every new `switch` over an Apple framework enum gets `@unknown default`.** Swift 6 makes this a hard error; catching it locally is cheaper than in CI.

---

## Appendix A — Constants that must not drift

| Constant | Value | Source |
|---|---|---|
| `g` | 9.80665 m/s² | CODATA / ISO 80000-3 |
| Analytic solver Δt | 0.005 s × 8 substeps = 1600 Hz | §4.6.1 |
| Accelerogram Δt | 0.005 s (200 Hz) | §4.2.4 |
| RealityKit physics step | 1/60 s (fixed, not configurable) | measured |
| Default ensemble size | 24 | §4.6.2 |
| Screening constant `k` | 1.6 | §4.6.1 |
| Risk exponent | `L^0.7` | §6.1 |
| Consequence weights | 0.28 / 0.22 / 0.14 / 0.12 / 0.10 / 0.08 / 0.06 | §6.3 |
| Band boundaries | 24/25, 49/50, 74/75 | §6.6 |
| LLM mass clamp | `[0.40 × prior.low, 2.50 × prior.high]` | §5.6.3 |
| LLM σ floor | 15 % of the clamped estimate | §5.6.3 |
| LLM weight cap | `2 × w_prior` | §5.6.3 |
| LLM confidence gate | 0.35 | §5.6.3 |
| CoM LLM delta cap | ±0.15, clamped to [0.20, 0.75] | §5.6.2 |
| Stage assist cap | 35 % of `m·g·b` | §4.7.3 |
| Min simulated dimension | 0.02 m | measured contact margin |
| Max dynamic bodies | 150 | measured |
| LLM concurrency | 8 | measured |
| LLM per-request timeout | 12 s; room budget 20 s | measured |
| Doorway clear width | 0.815 m (32 in) | IBC 1010.1.1 |
| Helmet impact reference | 49 J (EN 397) / 50 J (EN 812) | §6.3 f1 |

## Appendix B — Open items to resolve during the build

1. **`ClassifyImageRequest.supportedIdentifiers` for `revision2` has never been enumerated on-device.** Print it on first run and diff against the revision-1 list. If `dresser` appears, widen the vision→archetype map and re-measure the LLM's marginal value.
2. **`gpt-5.4-mini` at 2.1 s is tempting** but answered the empty-carcass mass at confidence 0.93. Re-run the comparison with a prompt that hammers "INCLUDING contents"; if it then answers ~85 kg, the 3× price may buy a 3× latency win worth having.
3. **The prior table needs ~50 real weighings / spec-sheet lookups** to firm up its ranges. This is higher-leverage than any model change and is the compounding asset.
4. **Multi-frame consensus** — classifying 2–3 crops of the same object from different angles is likely worth more than a bigger model. Untested.
5. **Calibrate the §4.5.4 pulse-scaling constant** (`a_OT/(g tan α) ≈ 1 + 0.55·ω_p/p`) against our own solver on the El Centro / Sylmar / Kobe set before shipping the screening path.
6. **Multi-room `StructureBuilder`** is deliberately out of scope for v1, but `stop(pauseARSession: false)` keeps the door open. Do not close it.
7. **Dark mode** ships in v1.1 as a token swap; the dark values in §2.2 are already specified and must be kept current.






