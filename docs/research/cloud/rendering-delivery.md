# Getting a photorealistic, interactive result back onto the phone

Research note. **No application code was written.** Scope: once the cloud has produced a Gaussian
splat scene of the user's room, how does the user actually *see* it, and *see it shake*?

Written against `Ledge/Features/Simulate/Engine/` (RealityKit, iOS 18.0 deployment target), and
against `docs/research/camera-scan-arkit.md` and `docs/research/camera-scan-paper.md`.

---

## 0. Honesty ledger — read this before you trust anything below

**What I actually did:** read documentation, papers, vendor blogs, and pricing pages; read the Ledge
source tree (`Features/Simulate/Engine/*.swift`, `project.yml`). **I ran no benchmark, rendered no
splat, provisioned no VM, and shipped no build.** Every number below is either (a) quoted from a
named source, or (b) arithmetic I did from quoted numbers, and it is labelled which.

| Claim | Status | Confidence |
|---|---|---|
| RealityKit has first-party `GaussianSplatComponent` / `GaussianSplatResource`, iOS **27.0** beta | **Proven** — Apple's own docs JSON lists `iOS 27.0 (beta)`, iPadOS, macOS, Mac Catalyst, visionOS | High |
| That API is buffer-based (no file format assumed) and references `LowLevelBuffer`s so splats can be **animated over time** | **Proven** — Apple docs + WWDC26 session 279 | High |
| MetalSplatter (MIT) renders PLY / `.splat` / SPZ on iOS 18+, v1.0.0 shipped Feb 2026 | **Proven** — repo file listing + release tags, verified via GitHub API 2026-08-02 | High |
| iPhone 13 Pro Max renders **1 M Gaussians at 77.6 fps** (WebGPU, browser) and 4 M at 42.4 fps | **Measured by PlayCanvas**, published benchmark. Not measured by me. Browser, not native. | High for the browser figure; Medium as a proxy for native Metal |
| Scaniverse ships 1.5–3 M-Gaussian room captures and views them on iPhone | Reported by a third-party review of the product | Medium-High |
| SOG is ~10.5 bytes/Gaussian (42 MB for 4 M splats) | **Quoted** by PlayCanvas for one specific scene | High for that scene, Medium as a general rate |
| SPZ is ~10× smaller than PLY | **Quoted** by Niantic repeatedly, incl. SPZ 4 announcement | High |
| **A room-scale Ledge scene lands at 12–30 MB** | **My arithmetic** from the two rows above × an assumed 1.2–1.8 M splat budget | Medium — the splat budget is an assumption, not a measurement |
| Azure `NV6ads_A10_v5` = $0.454/hr Linux East US; `NV36ads_A10_v5` = $3.20/hr; `NC4as_T4_v3` = $0.526/hr | Quoted from pricing aggregators (CloudPrice, Thunder Compute), Jul–Aug 2026 | Medium — **verify on the Azure calculator before budgeting**, these are third-party scrapes |
| Cost per pre-rendered simulation clip ≈ $0.01–0.05 of GPU time | **My arithmetic**, from an *estimated* server-side splat render rate | **Low — this is an inference, not a measurement.** Benchmark before quoting it to anyone |
| Microsoft's `Azure/Unreal-Pixel-Streaming` reference solution is **archived**, last push 2024-06-17 | **Proven** — GitHub API, checked 2026-08-02 | High |
| Disocclusion holes (the un-observed floor behind a toppling bookcase) will be visible | **Inference from first principles.** Nobody measured this for us. It is the single biggest visual risk and it is not a delivery-mode problem — it bites every option except art-directed pre-rendered video | High that it happens; Unknown how bad it looks |
| Cross-object alpha ordering when many independently-moving splat groups interpenetrate | **Open question.** I found no authoritative answer. Section 4.5 gives the architecture that avoids it | Low — needs a spike |

**The single most important thing in this document is not a number.** It is §2: Ledge's simulation
already runs on the phone, and shipping geometry beats shipping pixels *because of that*. If you read
one section, read that one.

---

## 1. Recommendation, in one page

**Ship option 2 — download a compressed splat scene and render it on the device — with a thin slice
of option 3 (a pre-rendered "hero" clip) added later if and only if the disocclusion artefacts in
§4.5 turn out to look bad.**

Expected payload: **12–30 MB** for the interactive room, typical **~20 MB**, preceded by a **~2–3 MB**
coarse level-of-detail chunk that puts a complete (blurry) room on screen in about a second.

The delivery mode:

```
Azure GPU job  ──►  Blob Storage  ──►  Azure Front Door (CDN)  ──►  iPhone
                    scene.sog / scene.spz            ~20 MB, one GET
                    + manifest.json
                    + per-object splat index

iPhone: RealityKit scene (already exists) ── SceneBuilder swaps box meshes
        for splat groups ── EarthquakeSimulator drives per-object Transforms
        at 60 fps, exactly as it does today ── whole-room shake is a world/camera
        transform, free.
```

Why, in four sentences:

1. **The simulation is already on the phone, is 688-tests-validated, and is the most valuable code in
   the product.** Cloud rendering requires re-implementing Housner rocking-block physics server-side
   or streaming its results — either way you duplicate or fragment the thing that makes Ledge Ledge.
2. **The interaction the product needs is exactly the interaction that streaming is worst at**: orbit,
   scrub, re-run at a different magnitude, compare before/after. On-device that is free and offline;
   streamed it is a GPU-minute and a round-trip each time.
3. **The hardware clears the bar with room to spare.** A five-year-old iPhone 13 Pro Max does 1 M
   Gaussians at 77.6 fps *in a browser*. Ledge needs ~1.5 M in native Metal on an A16-or-later phone.
4. **The cost difference is real but it is not the argument.** 20 MB of CDN egress is $0.0017. Three
   minutes of interactive pixel streaming is roughly $0.02–0.11 depending on how well you pack the
   GPU. Neither number decides anything. **Engineering effort, latency, offline replay, and battery
   decide it**, and they all point the same way.

**What would change this recommendation:** if the splat scenes come back at 4–6 M Gaussians and can't
be decimated below ~2 M without looking bad; or if per-object splat segmentation (a dependency, see
§4.4) proves unreliable; or if disocclusion holes are so ugly that only an art-directed camera path
saves the shot. Any one of those pushes you to option 3. None of them push you to option 1.

---

## 2. Why Ledge is not a generic splat viewer, and why that decides everything

I read the simulation engine before writing the rest of this. It matters more than any benchmark.

`Ledge/Features/Simulate/Engine/SceneBuilder.swift` builds a RealityKit scene where:

- every scanned object becomes **one `Entity`** tagged `StageBodyComponent(objectID: UUID)`;
- the floor, walls, windows and doors become entities tagged
  `StageArchitectureComponent(kind: .floor/.wall/.window/.door/.opening/.ceiling/.grid)`;
- masses, frictions, inertias and centres of mass come from `BodySpec`s, not from the renderer.

`EarthquakeSimulator.swift` drives it by writing `runtime.entity.transform` per object, and keyframes
`[UUID: Transform]` every `keyframeInterval` so playback can scrub backwards.

`SimulationView.swift` owns a `StageCameraState` (yaw / pitch / distance / target, user-draggable).

**So the shape of the animation is already `[UUID: Transform]` at 60 Hz, and the shape of the scene is
already "one entity per object plus a static shell."** That is *precisely* the interface a segmented
Gaussian splat scene wants. The delivery problem reduces to: replace each entity's box
`ModelComponent` with a splat group covering the same object, keep everything else.

Three consequences:

**(a) The cloud does not need to simulate anything.** It needs to return geometry + appearance +
a segmentation into `objectID`s. The simulation stays where it is, tested, offline, instant, and
re-runnable at any magnitude the user picks. If instead you pixel-stream, the server must run the
physics, which means porting `EarthquakeSimulator`, `SimulationScenario`, `MassEstimator`,
`FrictionDatabase` and the RealityKit physics contract to a Linux GPU box. That is a rewrite of the
best-tested code in the app, into a second language, with a second set of bugs, permanently forked.
**This is the argument. Everything else is detail.**

**(b) "The whole room should shake" is nearly free on device and awkward in the cloud.** On device:
put the static shell under one root entity and apply the ground-motion displacement to that root
(or, equivalently, to the camera), and every wall, floor and unmoving object inherits it. The
`StageCameraState` already exists to be driven by "an automatic director". Sub-day of work.
In a streamed world it's the same maths but it happens on a machine that doesn't have the seismic
model yet.

**(c) The splat scene must be segmented, or none of this works.** A single monolithic splat cloud
cannot topple a bookcase. Segmentation (SAM-family masks lifted to 3D, or per-object splat groups
trained from the detected boxes) is therefore a **hard dependency of the delivery plan** and belongs
in the reconstruction document, not this one. Flag it as a schedule risk. If segmentation fails, the
fallback is: render the splat as a *static photoreal backdrop* and topple untextured boxes in front
of it — which is worse than today in some ways and better in others, and is a real fallback, not a
disaster.

---

## 3. Option 1 — render in the cloud, stream to the phone

Two genuinely different sub-options that get lumped together and shouldn't be.

### 3.1 Pre-render an MP4 and hand it back (non-interactive)

The server renders the simulation offline at 1080p or 1440p60, encodes with NVENC, uploads an MP4,
and the phone plays it with `AVPlayer`. Nothing exotic. No WebRTC, no session orchestration, no
signalling server, no autoscaler.

**Cost.** The render is short. Estimating from a published figure that an RTX 3080 Ti renders 6.1 M
splats at 147 fps, an A10 (roughly 0.6× a 3080 Ti in raster throughput) rendering a 1.5 M-splat scene
should land in the low hundreds of fps at 1080p. A 30-second clip at 60 fps is 1 800 frames →
**order-of 5–15 seconds of GPU time**. NVENC encode is not the bottleneck (Ampere-class NVENC is
quoted at ~2 000 fps aggregate at 1080p; data-centre GPUs have no artificial concurrent-session cap,
unlike consumer GeForce which was historically 3–5 and has since been raised to 8). At $3.20/hr for a
full-A10 `NV36ads_A10_v5`, **15 s of GPU ≈ $0.013**; allow 10× for process start, scene load, upload
and you are still under $0.15 per clip.

> **This costing is an inference, flagged Low confidence in §0.** The 147-fps figure is for a
> different GPU, different scene, unstated resolution. Benchmark it. But the conclusion — "rendering a
> short clip is cheap relative to reconstructing the scene in the first place" — is robust to being
> wrong by 10×.

**Payload.** 30 s of 1080p60 HEVC at 5 Mbit/s ≈ **19 MB**; at 8 Mbit/s ≈ 30 MB. Egress at $0.087/GB
(Zone 1, after the 100 GB/month free allowance) ≈ **$0.0017–0.0026 per clip**. HEVC hardware decode is
universal on iPhone; AV1 hardware decode only exists from A17 Pro (iPhone 15 Pro) forward, so **use
HEVC, not AV1**, for a "works on any phone" product.

**What it buys you.** Two things, and they're not nothing:

- **Art direction.** You choose the camera path. That means you can choose paths that never look at
  the un-reconstructed void behind the bookcase (§4.5). A pre-rendered clip is the only delivery mode
  where reconstruction failures can be *hidden* rather than *exhibited*.
- **Guaranteed quality on any device.** No splat budget, no thermal throttling, no "this iPhone SE
  can't do it." A 2019 phone plays the same video as a 2026 phone.

**What it costs you.** The user cannot orbit, cannot scrub meaningfully (they can scrub the video, but
they can't move the camera), cannot re-run at a different magnitude without another cloud round-trip
and another wait, and cannot look at it on the plane. Every "what if" question — the actual product
question — becomes a network request.

**Verdict:** a good *supplement*, a bad *primary*. Keep it in your pocket for §5.

### 3.2 Interactive pixel streaming over WebRTC

The server runs a live renderer, encodes each frame with NVENC, ships it over WebRTC, and the phone
sends back touch input. This is what Unreal Pixel Streaming, NVIDIA CloudXR and GeForce NOW do.

**Latency.** Real cloud-gaming services hit sub-30 ms to sub-40 ms click-to-pixel *on wired or
good Wi-Fi to a nearby datacentre with per-title engineering (NVIDIA Reflex) and edge PoPs*. Ledge
would have one or two Azure regions, no Reflex equivalent, and mobile clients. The honest expectation
for a small team is **60–120 ms glass-to-glass on good Wi-Fi in-region, and visibly worse on cellular
or cross-continent**. That is fine for orbiting a room. It is not fine for anything that needs to feel
direct, and it *always* feels worse than a native 60 fps RealityKit view that has zero.

Beware the "5G is 1 ms" claim that shows up in a lot of 2026 marketing copy — that is a radio-layer
theoretical figure, not an end-to-end application latency, and treating it as one is how people ship
disappointing products.

**Cost.** The scale-up cost is per concurrent user-minute, not per scan:

| SKU | GPU | vCPU / RAM | $/hr (quoted) | $/min | Notes |
|---|---|---|---|---|---|
| `NV6ads_A10_v5` | 1/6 A10, 4 GB | 6 / 55 GiB | $0.454 | $0.0076 | Cheapest viable; **verify NVENC is exposed on the fractional vGPU profile before committing** |
| `NV12ads_A10_v5` | 1/3 A10, 8 GB | 12 / 110 GiB | ~$0.91 | $0.015 | |
| `NV36ads_A10_v5` | full A10, 24 GB | 36 / 440 GiB | $3.20 | $0.053 | Pack several sessions per VM to amortise |
| `NC4as_T4_v3` | T4, 16 GB | 4 / 28 GiB | $0.526 | $0.0088 | Spot quoted at $0.18/hr — but spot eviction mid-session is user-visible |

A 3-minute interactive session on a 1/6-A10 is **$0.023 of GPU** *if the VM is already warm and
perfectly packed*. It never is. Assume 20–30 % utilisation once you account for boot time, idle
warm capacity and the tail of a session, and the realistic figure is **$0.08–0.12 per session**.
Still small. **Cost is not why this is the wrong answer.**

**Operability is why.** What a small team actually signs up for:

- A **signalling server**, a **matchmaker/session broker**, a **TURN server** (a meaningful share of
  mobile clients will not do direct UDP), a **VM scale set**, an autoscaler with a warm pool, and
  health checking that can tell "GPU process wedged" from "user went to lunch".
- **Cold start.** An Azure GPU VM boot plus driver init plus app launch plus scene load is minutes,
  not seconds. So you either keep warm capacity burning money at 3 a.m. or you make some users wait
  through a boot. Microsoft's own reference architecture solves this with VMSS + a matchmaker with
  autoscaling policies — i.e. it agrees the problem is real and non-trivial.
- **Microsoft's `Azure/Unreal-Pixel-Streaming` reference solution is archived** (last push
  2024-06-17, verified via the GitHub API on 2026-08-02). The Learn documentation is still up, but
  the code you'd start from is unmaintained. That is a meaningful signal about how much support you'd
  get.
- **iOS client work.** You need a native WebRTC stack. LiveKit's Swift SDK (iOS/macOS/visionOS,
  Pion-based SFU server in Go) is the sane starting point and is actively maintained — but you are
  now operating an SFU *and* a GPU fleet, for a feature that RealityKit gives you locally for free.
- **NVIDIA CloudXR** is alive (CloudXR Suite: Essentials / Server Extensions / Client Extensions, with
  ongoing L4S work with Ericsson) but it is aimed at *XR headsets* — it streams stereo, pose-predicted
  frames to a HMD. Ledge is a handheld app looking at a virtual room. Using CloudXR here means paying
  the complexity of a headset-grade pipeline for none of its benefits.
- **GeForce NOW** is the proof that this *can* be world-class — and also the proof of what it takes:
  purpose-built datacentres, per-title integration, edge PoPs on multiple continents, and a decade of
  engineering. Reading GFN as "so streaming is solved" is exactly backwards.

**Verdict: no.** Not on cost, but on the fact that it forces the seismic engine into the cloud (§2a),
adds a permanent operational surface, makes the product require connectivity forever, and delivers a
*worse-feeling* interaction than the thing it replaces. If the phone genuinely could not render the
scene, this would be the answer. The phone can.

---

## 4. Option 2 — download a splat scene and render it on device

### 4.1 How big is a room-scale splat scene?

Bytes per Gaussian, by format. The first two rows are quoted; the rest is arithmetic from quoted
ratios and is marked.

| Format | Bytes / Gaussian | SH support | 1.5 M splats | Source / basis |
|---|---|---|---|---|
| **PLY (raw 3DGS, SH deg 3, fp32)** | ~248 | full deg 3 | **~372 MB** | 62 floats/splat; matches the widely-quoted "~248 bytes per Gaussian" |
| **`.splat`** | 32 | DC only | **48 MB** | 12 B pos + 12 B scale + 4 B RGBA + 4 B quat |
| **SPZ (Niantic, ZSTD)** | ~25 (deg 3), ~12–16 (deg 0–1) | 0–4 | **~37 MB / ~18–24 MB** | Derived from Niantic's "~10× smaller than PLY" and the quoted "250 MB PLY → ~25 MB SPZ" |
| **SOG / Streamed SOG (PlayCanvas)** | ~10.5–14 | palettised | **~16–21 MB** | Quoted: skate park 4 M splats = 42 MB (10.5 B/splat); church 4 M = 55 MB (13.75 B/splat) |
| **KSPLAT** | ~23 | partial | ~34 MB | Quoted: 500 K scene = 11.4 MB |

**What splat budget does a Ledge room actually need?** This is the assumption the whole size estimate
rests on, and it is *not* measured:

- Scaniverse's cloud path produces **1.5–3 M** Gaussian room scenes, reported as near-indistinguishable
  from workstation training.
- A general "room-scale from 300–500 photos" capture is quoted at **3–6 M** Gaussians.
- But Ledge is a *constrained* case: one room, one continuous capture path, viewed on a 6-inch screen,
  and the user orbits within a limited envelope near the capture path. It does not need view synthesis
  quality at arbitrary novel viewpoints.

**Assume a 1.2–1.8 M budget after cloud-side decimation, SH degree 0–1.** (SH degree 3 buys
view-dependent specularity that costs 3–5× the payload and is mostly wasted on matte domestic
surfaces — walls, upholstery, wood. Degree 1 is the right default; degree 0 is the right *fallback*.)

**Headline number: 12–30 MB, typical ~20 MB, in SOG or SPZ, SH degree 0–1.**

Download time at 20 MB: ~3 s on 50 Mbit/s Wi-Fi, ~8 s on 20 Mbit/s LTE. CDN egress cost per scan:
**$0.0017**. This is not a constraint on anything.

### 4.2 Can an iPhone render 1–3 M Gaussians at 60 fps?

**Yes for 1–1.5 M, probably yes for 2 M on recent hardware, uncertain above 3 M.** The best evidence
is PlayCanvas's published SuperSplat benchmark:

| Device | Splats | WebGL 2 | WebGPU |
|---|---|---|---|
| iPhone 13 Pro Max (A15, 2021) | 1 M | 38.1 fps | **77.6 fps** |
| iPhone 13 Pro Max | 4 M | 20.4 fps | **42.4 fps** |
| Apple M4 Max | 10 M | 48 fps | 124 fps |
| Apple M4 Max | 35 M | 13.3 fps | 75.8 fps |

Read that first row carefully. That is a **five-year-old phone**, in a **browser**, through a
**JavaScript/WebGPU** stack, clearing 60 fps at 1 M splats and doing 42 fps at *four* million. A
native Metal renderer on an A17/A18/A19 has substantially more headroom than that. Scaniverse ships
1.5–3 M-splat scenes viewed on iPhone as a consumer product.

**Where the time actually goes.** The per-frame cost is (i) depth-sort every visible splat,
(ii) rasterise a lot of overlapping alpha-blended quads. A GPU radix sort is quoted at 1–4 ms for
1 M splats on an RTX 3070; mobile studies find sorting is 30–40 % of frame time and that memory
bandwidth saturates during it. Two practical consequences for iOS:

- **Sort on the GPU, not the CPU.** The `laanlabs/metal-splats` toy sorts with `std::sort` on the main
  thread and is explicitly "a weekend hack"; do not copy that.
- **Overdraw and antialiasing dominate on Apple GPUs.** The single most useful field report I found:
  a Babylon.js user measured 30–40 fps on iPhone 15 Pro *and* iPhone SE 2 vs 60–120 fps on Samsung
  S22/S24, and the entire gap was **MSAA bandwidth on high-DPI displays**. Disabling AA took the
  iPhones to a stable 60. Render at a sensible backing scale, skip MSAA, use FXAA if you need it.
  Budget this as a *tuning* problem, not a *feasibility* problem.

### 4.3 What you'd render it with on iOS

| Option | Availability | What it gives you | What it costs you |
|---|---|---|---|
| **RealityKit `GaussianSplatComponent`** | **iOS 27.0 / iPadOS 27 / macOS 27 / visionOS 27 — currently beta** (Apple docs, verified 2026-08-02) | First-party. It's an ECS **Component**, so it drops straight onto the entities `SceneBuilder` already creates. `GaussianSplatResource` **references `LowLevelBuffer`s rather than copying**, explicitly "enabling animation over time". Config for activation functions, projection mode, **sorting mode**, colour space, SH degree. | Raises Ledge's floor from iOS 18 to iOS 27. Beta until ~Sept 2026. **No file loader** — you supply position/scale/rotation/opacity/SH buffers yourself, so you still need an SOG or SPZ decoder. |
| **MetalSplatter** (`scier/MetalSplatter`, **MIT**) | iOS 18+, macOS, visionOS. v1.0.0 Feb 2026, v1.0.1 Feb 2026, active (last push May 2026, 708★) | Reads **and writes** PLY, `.splat`, **SPZ** (`SPZSceneReader`/`SPZSceneWriter` in `SplatIO`). Format autodetection. Stereo for visionOS. Recent releases cut memory 50 % and raised frame rate ~75 %. | It is a standalone Metal renderer, not a RealityKit component — compositing it with a RealityKit scene means either a `LowLevelMesh`/custom-material bridge or running two renderers. **No SOG support** (as of the file listing I checked). Documentation is admittedly missing. |
| **`LowLevelMesh` + your own Metal** | iOS 18 / visionOS 2 / macOS 15+ | Full control, stays inside RealityKit's scene graph and depth buffer | You are writing a splat renderer. Weeks, not days. |
| **`laanlabs/metal-splats`** | — | Educational reference for AR placement | CPU sort, no SH, **dual-licensed including the Inria 3DGS research licence that forbids commercial use without consent**. Do not ship this. |

**Recommended path:** build the delivery format as **SPZ first** (because MetalSplatter reads it today,
on iOS 18, MIT-licensed, and Niantic's SPZ 4 from May 2026 added parallel per-attribute ZSTD streams,
3× faster encode, 33–52 % faster time-to-render, and a plaintext 32-byte header you can inspect
without decompressing). Then, when iOS 27 is the deployment floor, move the *renderer* to
`GaussianSplatComponent` while keeping the same wire format — the API takes raw buffers, so an SPZ
decoder feeds it directly. **Emit SOG in parallel** if and when you want the smaller payload and the
streamed-LOD story (§7); the conversion is `splat-transform` (MIT, PlayCanvas, actively maintained,
1268★, last push 2026-07-31), which is a CLI you can run in the cloud job.

### 4.4 Making it move: the architecture that matters

The thing that makes this work — and the thing that a naive implementation gets wrong — is **how you
apply per-object rigid transforms without destroying the global depth sort.**

**Wrong:** N separate splat resources, one per object, each sorting its own splats. Correct blending
between two objects requires a *global* back-to-front order over all splats; per-resource sorting
gives you correct order *within* an object and whatever the draw order says *between* objects. When a
toppling bookcase interpenetrates a sofa, you get visible popping.

**Right:** one splat buffer for the whole room, plus a parallel `objectID: uint16` per splat, plus a
small table of `[objectID → float4x4]` updated each frame from `EarthquakeSimulator`'s existing
`[UUID: Transform]`. A compute shader transforms position and rotation (and rotates the SH basis, if
you keep SH degree ≥ 1) into a scratch buffer; then one global radix sort; then one draw.

This is exactly the usage `GaussianSplatResource` documents: it *references* `LowLevelBuffer`s rather
than copying them, "enabling animation over time". With MetalSplatter you would fork it to add the
object-ID channel and the transform pass — a few hundred lines, not a rewrite.

Cost: one extra pass over ~1.5 M elements per frame. Trivial next to the sort.

**Whole-room shake:** apply the ground-motion displacement to the static shell's group transform
(objectID 0) and to `StageCameraState`. No extra machinery.

**SH rotation caveat:** if you keep SH degree ≥ 1, rotating an object requires rotating its SH
coefficients, or the object's view-dependent shading will be wrong as it tips. Degree 1 rotation is a
3×3 matrix multiply per splat and is cheap; degree 3 is a 15×15 block-diagonal and is not. **A further
argument for SH degree 0–1.** With degree 0 the problem vanishes entirely.

### 4.5 What actually breaks — read this before promising photorealism

**1. Disocclusion. This is the big one.** A splat scene records only what the camera saw. The floor
*behind* and *under* the bookcase, the wall *behind* the wardrobe, the carpet *under* the sofa — none
of it was ever observed. The moment the simulation tips that bookcase over, the renderer has to draw
something in the space it vacated, and there is nothing there. You get a hole, a smear, or a
stretched ghost.

This is **not** a delivery-mode question. It is inherent to reconstructing from one walk-through, and
it hits option 2 and option 1's interactive mode equally. Mitigations, roughly in order of effort:

- **Constrain the camera.** Keep the orbit envelope near the capture path and near eye height. Cheap,
  effective, and the `StageCameraState` clamps already exist.
- **Coach the capture** to sweep low and include floor-to-object junctions (`ScanCoach` exists;
  `docs/research/camera-scan-guidance.md` covers the coverage model).
- **Inpaint the shell in the cloud.** Remove the segmented object's splats, render the hole from a few
  virtual viewpoints, 2D-inpaint, and re-fit splats into the gap. This is a real technique, it costs
  GPU minutes, and it is a research project on its own. Don't put it in v1.
- **Art-direct around it** — which only works for pre-rendered video, and is §5's argument.

**Say this out loud in the product.** "We rebuilt what the camera saw" is honest; "photorealistic
digital twin" is not, the first time a user sees through their own sofa.

**2. Memory and thermals.** 1.5 M splats × ~60 B of GPU-resident data ≈ 90 MB, plus a scratch copy for
the transformed positions, plus sort keys — call it **200–300 MB of GPU-visible memory**, which is
fine on any modern iPhone but is not free alongside a RealityKit scene and a video capture buffer.
Sustained 60 fps splat rendering with a per-frame global sort **will** warm the phone; a 20–30 second
simulation is well inside the thermal budget, an "orbit your room forever" mode is not. Cap the
free-look duration or drop to 30 fps when idle.

**3. Splat rendering does not interact with RealityKit lighting or shadows.** Splats carry baked
appearance. A toppling bookcase will not cast a shadow on the floor and will not darken as it enters
shade. Options: accept it (most viewers do), or composite a cheap contact-shadow blob under moving
objects. The current untextured build gets real shadows (`castShadows` is a `SceneBuilder.Options`
field) — going photoreal is a *regression* on this specific axis. Worth knowing before it surprises
someone in review.

**4. `GaussianSplatComponent` is beta.** iOS 27 ships in ~September 2026. Adopting it as the primary
renderer before it's out of beta, and raising the deployment floor from 18.0 to 27.0, drops a large
share of the installed base. Hence "MetalSplatter now, RealityKit later" in §4.3.

**5. Cross-object blending order** — solved by the single-buffer architecture in §4.4, but only if you
build it that way from the start. Retrofitting it is painful.

### 4.6 Verdict

**Recommended.** It is the best experience, it is the cheapest to run, it works offline, it preserves
the on-device seismic engine as the single source of truth, and it drops into an entity/transform
architecture that already exists in the codebase.

---

## 5. Option 3 — hybrid

The version worth building, if you build it:

- **Always** download the interactive splat scene (§4) — that is the product.
- **Additionally**, have the cloud render a 15–25 second "hero" MP4 of the collapse along a
  hand-authored camera path, at a quality and framing the phone can't match, with the camera chosen
  to look away from the un-reconstructed regions. Roughly 10–20 MB, roughly $0.02 of GPU.
- Show the hero clip first (it can be ready before the full-detail splat finishes), then hand the user
  the interactive scene to poke at.

**When this is worth it:** if §4.5's disocclusion artefacts turn out to look bad. The pre-rendered
clip is the only mode where you control what the user is allowed to look at.

**When it isn't:** if the reconstruction is clean. Then it's a second rendering path, a second
pipeline, and a second thing to keep in sync with the physics for a marginal gain.

**Decide this after a spike, not now.** The information you need — "how bad do the holes look?" — is
one reconstruction and one screenshot away, and nobody has taken that screenshot yet.

What is **not** worth building: the "decimated splat for interaction + streamed high-quality
simulation" split that the brief floats. If the phone can render the splat at all, it can render it
during the simulation; the simulation doesn't add splats, it just moves them. There is no quality
cliff at simulation time to justify a second delivery channel.

---

## 6. Mesh extraction as a low-end fallback

For a device that can't render splats — or as a lightweight AR/share artefact — extract a textured
mesh from the splat scene.

| Method | How | Reported cost | Indoor quality |
|---|---|---|---|
| **SuGaR** (CVPR 2024) | SDF-like regularisation forces Gaussians onto surfaces, then Poisson reconstruction, then optional refinement | Authors' script: **~30 min on a single GPU** typical, 20–45 min depending on scene/GPU; "short" refinement adds a few minutes; some scenes under 10 min | Explicitly criticised in the literature for **struggling with large smooth areas such as floors and walls** — i.e. the majority of a room |
| **2DGS** (SIGGRAPH 2024) | Flat 2D Gaussian primitives + TSDF fusion of rendered depth maps | Mesh extraction quoted at **10–30 min** depending on resolution | Better normals and surface consistency than 3DGS; the standard choice for indoor surfaces. `2DGS-Room` adds indoor-specific geometric constraints |
| **GOF** (Gaussian Opacity Fields) | Ray-traced volume rendering → extract level set directly, no Poisson or TSDF | Comparable order | Designed for unbounded scenes; avoids the TSDF resolution/truncation tuning |
| **2D-SuGaR** (2026, arXiv 2605.00569) | Surface-aware variant | Not reported here | Claims SOTA mesh reconstruction on DTU while keeping novel-view quality |

**Practical read:** if you want a mesh from an indoor scene in 2026, **2DGS with TSDF fusion is the
default**, not SuGaR — SuGaR's documented weakness (flat walls and floors) is exactly Ledge's content.
Budget **10–30 min of extra GPU per scan**, which roughly doubles a 10–15 min reconstruction job and
is therefore **not** something to run on every scan by default.

**Where a mesh is genuinely worth it, independent of low-end fallback:**

- **Collision geometry.** Ledge's physics uses boxes today and that is *deliberate and validated*.
  Don't replace it with a mesh. But a mesh floor/wall could improve contact realism if it ever
  matters. Low priority.
- **Export / share / AR placement.** A `.usdz` textured mesh is what iOS Quick Look, AirDrop, and
  "send this to my landlord" want. A splat is not shareable outside the app; a USDZ is.
- **Devices below the splat bar.** An iPhone that can't do 1 M splats can trivially do a 200 K-triangle
  textured mesh in RealityKit with real lighting and shadows.

**Quality expectation, stated honestly:** the mesh will look *worse* than the splat and *better* than
today's untextured boxes. Baked texture, no view-dependent effects, smoothed geometry, and it will
still have the disocclusion holes from §4.5 — as actual holes in the mesh, which at least you can cap.

**Recommendation:** build it as a *second output of the same cloud job*, gated behind a device-class
check and a "share" action. Do not put it on the critical path.

---

## 7. Progressive delivery — what can the user see in the first few seconds?

Yes, and this is well-trodden ground.

**Streamed SOG / LOD (PlayCanvas)** is the mature answer for splats. Instead of one monolithic file,
`splat-transform` / SuperSplat emits **a folder of SOG chunks plus a manifest**. The viewer downloads
the lowest LODs first — "a stable, complete image on screen almost immediately" — then fetches higher
detail on demand and right-sizes the Gaussian count to the device. A published example: a **68 MB**
streamed-LOD build cold-loads from a CDN in a few seconds. KSPLAT does something similar with
progressive loading (first frame at 0.3 s, full load 0.9 s on an M1 MacBook Air).

**For Ledge, the ladder should be:**

| t | What the user sees | Where it comes from | Size |
|---|---|---|---|
| **0 s** | **The boxy room they already get today**, live, on-device | ARKit planes + the existing `RawCapturedRoom` → `SceneBuilder` path. **This already exists and already works.** | 0 bytes |
| **~1 s after job completes** | Blurry-but-complete photoreal room, correct colours and layout | LOD 0 SOG chunk, ~150–250 K splats | **~2–3 MB** |
| **~5–10 s** | Full-quality room | Remaining LOD chunks | **~15–25 MB total** |
| on demand | Mesh / USDZ export | Second cloud output (§6) | ~5–15 MB |

**Caveat you must not skip:** streamed SOG has no first-party iOS reader today. MetalSplatter reads
PLY / `.splat` / SPZ. So progressive delivery on iOS means either (a) writing an SOG/streamed-SOG
decoder in Swift (the spec is open and simple — `meta.json` + lossless WebP images with 16-bit
positions split across two textures, smallest-three 26-bit quaternions, k=256 k-means codebooks for
scale and DC colour, Morton-ordered so it's GPU-ready with no reshuffling), or (b) faking the ladder
with **two SPZ files** — a ~2 MB decimated one and a ~20 MB full one. **(b) is the right v1.** It gets
90 % of the perceived benefit for a day of work instead of a fortnight.

---

## 8. What the phone shows while it waits — the product problem

A 2–10 minute cloud reconstruction is a bigger risk to this product than any rendering decision.
Three principles, in priority order.

**1. Never gate the risk report on the photorealism.** Ledge's value is "your bookcase will fall on
your child's bed; here are three straps that fix it." That verdict comes from geometry and physics
that the phone can compute from ARKit output *without waiting for anything*. The splat is the
*presentation layer*. Ship the report in <30 s as today, and let the photoreal scene arrive later as
an upgrade. If the cloud job fails entirely, the user still got the product.

This also means the failure mode of the entire cloud investment is "the app works, but looks like it
does today" — which is a survivable failure mode and a very good position to be in.

**2. The waiting screen is the existing app.** The user finishes their capture; the phone immediately
builds and shows the boxy room, runs the simulation, delivers the verdict. In the background the
video uploads and the GPU job runs. Then a banner: "Photoreal version ready — tap to see your actual
room shake." That is not a loading screen, it is a second act. This is the strongest argument for
keeping the existing on-device pipeline rather than replacing it with the cloud path.

**3. Make the wait survivable in the ways that waits are made survivable.**
- Upload in the background with `URLSession` background transfers so leaving the app doesn't kill it.
- Progress that reflects *real* stages ("uploading 42 %", "reconstructing", "compressing") not a fake
  spinner — the pipeline has genuine phase boundaries, use them.
- A local push notification on completion. Assume the user leaves the app; most will.
- Resumable: store the job ID, poll on relaunch, never make them re-scan.
- Set expectations *before* the upload, with a real number: "This takes about 5 minutes. We'll notify
  you." Under-promise on the number.
- A hard timeout with a graceful degrade to "we couldn't build the photoreal version, here's your
  report" — never a dead end.

---

## 9. Concrete delivery spec (what the other engineer builds)

**Cloud job outputs, per scan, into Blob Storage:**

```
scans/{scanId}/
  manifest.json          # versions, splat counts, object→splat-range map, units,
                         # gravity-up axis, capture-path polyline for camera clamping
  scene_lod0.spz         #  ~150–250 K splats, SH degree 0     →  ~2–3 MB
  scene_full.spz         #  1.2–1.8 M splats, SH degree 0–1    →  ~12–30 MB
  objects.json           # objectID (UUID, matching RawObject) → splat index ranges
  [optional] scene.sog / scene_streamed/   # smaller + LOD, once an iOS SOG reader exists
  [optional] mesh.usdz   # 2DGS+TSDF, ~200 K tris, for share/export/low-end (§6)
  [optional] hero.mp4    # 1080p60 HEVC ~5 Mbit/s, 15–25 s      →  ~10–20 MB (§5)
```

**Azure resources this implies (delivery side only; reconstruction is a separate doc):**

- **Blob Storage** (hot tier) for the artefacts. Lifecycle rule to cool/delete after N days.
- **Azure Front Door Standard** in front of it. Note the **$35/month base fee** and $0.02/GB
  edge-to-origin on cache misses; egress from a Zone 1 edge is ~$0.0825/GB vs ~$0.087/GB direct, so
  **at Ledge's likely volume Front Door is a latency and TLS/caching decision, not a cost saving** —
  direct blob egress with SAS URLs is a perfectly defensible v1 and saves the $35.
- **100 GB/month of egress is free** across all Azure services, which at 20 MB/scan is ~5 000 scans
  a month before you pay a cent for delivery.
- **No GPU VM is needed for delivery** under the recommended option. That is the point.

**Client work, in order:**

1. SPZ reader in Swift — or adopt MetalSplatter's `SPZSceneReader` wholesale (MIT).
2. Splat renderer wired into the existing RealityKit stage: single global buffer + per-splat
   `objectID` + transform table + GPU radix sort (§4.4).
3. `SceneBuilder` gains a mode where each `StageBodyComponent` entity carries a splat group instead of
   a box `ModelComponent`; `StageArchitectureComponent` entities become the static shell group.
   **`EarthquakeSimulator` should not need to change at all.**
4. Ground-motion transform applied to the shell root and `StageCameraState`.
5. Orbit clamping to the capture-path envelope from `manifest.json` (§4.5 mitigation).
6. Background upload, job polling, local notification, resumable state (§8).

---

## 10. What I would test first — a 3-day spike, in priority order

Every one of these attacks a *Low* or *Medium* confidence row in §0. None of them require the cloud
pipeline to exist.

1. **Take one existing public room-scale splat scene (~1.5 M splats), convert to SPZ, load it in
   MetalSplatter on the oldest iPhone you support, and measure fps and thermals over 5 minutes.**
   This is half a day and it either confirms or kills the entire recommendation.
2. **Delete one object's splats from a scene and orbit around the hole.** Screenshot it. This is the
   §4.5 question and it decides whether you need option 3. Half a day.
3. **Prototype the per-object transform + global sort** on that scene with two hand-segmented groups,
   and check for blending artefacts when they interpenetrate. One day.
4. **Verify Azure pricing on the official calculator**, and confirm NVENC is exposed on the fractional
   `NV6ads_A10_v5` vGPU profile *if* anyone still wants option 1. One hour.
5. **Measure actual server-side splat render throughput** on the GPU SKU you pick, so §3.1's cost
   inference becomes a measurement. One hour once a GPU exists.

---

## 11. Things I could not establish

Stated so nobody mistakes silence for a green light.

- **Native Metal splat fps on a current iPhone.** All my mobile numbers are browser/WebGPU or
  third-party product claims. Spike item 1.
- **Whether `GaussianSplatComponent` handles many independently-transformed splat groups with correct
  global blending**, or whether you must build the single-buffer architecture yourself. Apple's docs
  describe sorting *modes* but not cross-resource ordering.
- **How bad disocclusion looks.** Nobody has produced the picture.
- **Whether a 1.5 M-splat budget is enough for a room to look convincing at phone viewing distance.**
  Assumed from Scaniverse's 1.5–3 M range; not validated for Ledge's viewing envelope.
- **SPZ's licence.** MIT per the GitHub repo metadata (verified via API), but the README didn't state
  it in the section I fetched — confirm the LICENSE file before shipping.
- **Whether Azure's fractional A10 vGPU profiles expose NVENC.** Only matters if you revisit option 1.
- **Server-side splat render throughput.** The §3.1 costing is arithmetic on a borrowed benchmark.

---

## 12. References

**Formats and compression**
- Niantic Labs, `spz` — https://github.com/nianticlabs/spz (MIT per repo metadata; last push 2026-08-01). Format: 24-bit fixed-point positions, 8-bit log scales, smallest-three 10-bit quaternions, 8-bit alpha/colour, 0–72 SH coefficients at 8 bits.
- Niantic Spatial, *SPZ 4 is here* — https://www.nianticspatial.com/blog/spz4 (6 parallel ZSTD streams, 3× faster encode, 33–52 % faster time-to-render, 32-byte plaintext header, SH degree 4, no 10 M-point cap)
- PlayCanvas, *Open Sources SOG* — https://blog.playcanvas.com/playcanvas-open-sources-sog-format-for-gaussian-splatting/ (skate park: 4 M splats, 1 GB PLY → 42 MB SOG)
- PlayCanvas, *Adopts SOGS for 20x compression* — https://blog.playcanvas.com/playcanvas-adopts-sogs-for-20x-3dgs-compression/ (church: 4 M splats → 55 MB)
- PlayCanvas, *The SOG Format* — https://developer.playcanvas.com/user-manual/gaussian-splatting/formats/sog/ (full spec: meta.json + lossless WebP, 16-bit split positions, 26-bit quaternions, k=256 codebooks, Morton order)
- PlayCanvas, *Streamed SOG / LOD tutorial* — https://developer.playcanvas.com/tutorials/gaussian-splat-streaming-lod/
- `playcanvas/splat-transform` — https://github.com/playcanvas/splat-transform (MIT, 1268★, active 2026-07-31)
- Format size comparisons — https://swyvl.io/blog/gaussian-splat-formats-ply-spz-ksplat/ · https://splat.host/docs/splat-formats

**On-device rendering**
- PlayCanvas, *WebGPU and Streaming bring huge performance wins* — https://blog.playcanvas.com/new-in-supersplat-webgpu-and-streaming-bring-huge-performance-wins/ (**iPhone 13 Pro Max: 1 M splats 77.6 fps WebGPU / 38.1 fps WebGL2; 4 M: 42.4 / 20.4**)
- `scier/MetalSplatter` — https://github.com/scier/MetalSplatter (MIT, 708★, v1.0.1 Feb 2026; `SplatIO` reads/writes PLY, `.splat`, SPZ)
- `laanlabs/metal-splats` — https://github.com/laanlabs/metal-splats (**Inria 3DGS research licence — not commercially usable**; CPU `std::sort`; "weekend hack")
- Apple, *GaussianSplatComponent* — https://developer.apple.com/documentation/realitykit/gaussiansplatcomponent (**iOS/iPadOS/macOS/Mac Catalyst/visionOS 27.0, beta**)
- Apple, *GaussianSplatResource* — https://developer.apple.com/documentation/realitykit/gaussiansplatresource (references `LowLevelBuffer`s, "enabling animation over time"; sorting mode, projection mode, SH degree; **no file loader**)
- Apple, *Explore advances in RealityKit*, WWDC26 session 279 — https://developer.apple.com/videos/play/wwdc2026/279/
- Apple, *Gaussian splats on visionOS* — https://developer.apple.com/documentation/visionos/gaussian-splats-on-visionos
- Babylon.js forum, iOS vs Android splat performance — https://forum.babylonjs.com/t/gaussian-splat-low-performance-on-ios-devices-vs-android/62455 (**MSAA bandwidth was the whole gap; disabling AA → stable 60 fps on iPhone**)
- *Optimizing 3D Gaussian Splatting for Mobile GPUs*, arXiv:2511.16298 (sorting ≈ 30–40 % of frame time; bandwidth-bound)
- `vismaychuriwala/WebGPU-Gaussian-Splat-Viewer` (GPU radix sort, 1 M+ at 50+ fps) · GPU radix sort quoted at 1–4 ms/1 M on RTX 3070

**Cloud rendering / streaming**
- Epic, *Pixel Streaming in Unreal Engine* — https://dev.epicgames.com/documentation/unreal-engine/pixel-streaming-in-unreal-engine
- Microsoft Learn, *Unreal Pixel Streaming in Azure* / *…at Scale* — https://learn.microsoft.com/en-us/gaming/azure/reference-architectures/unreal-pixel-streaming-in-azure (matchmaker VM + VMSS of GPU signalling/app VMs, connection-based autoscale)
- `Azure/Unreal-Pixel-Streaming` — https://github.com/Azure/Unreal-Pixel-Streaming — **ARCHIVED, last push 2024-06-17** (verified via GitHub API 2026-08-02)
- NVIDIA, *CloudXR SDK / CloudXR Suite* — https://developer.nvidia.com/cloudxr-sdk · https://developer.nvidia.com/blog/scale-xr-workflows-with-nvidia-cloudxr-suite (Essentials / Server Extensions / Client Extensions; L4S work with Ericsson)
- NVIDIA, *Video Codec SDK benchmarks* — https://developer.download.nvidia.com/designworks/video-codec-sdk/Video-Benchmark-Ada-July-2023.pdf (fetched; tables not machine-extractable — re-check manually before quoting encode throughput)
- Consumer NVENC concurrent-session cap raised to 8 — https://videocardz.com/newz/nvdia-geforce-gpus-now-support-up-to-8-concurrent-nvenc-encoding-sessions (data-centre GPUs are uncapped)
- `livekit/client-sdk-swift` — https://github.com/livekit/client-sdk-swift (Swift WebRTC client, iOS/macOS/visionOS)
- AV1 hardware decode on iPhone begins with A17 Pro / iPhone 15 Pro — https://bitmovin.com/blog/av1-playback-support/ (**use HEVC for universal support**)

**Azure pricing** (third-party scrapes — verify on the official calculator)
- `NV6ads_A10_v5` $0.454/hr Linux East US — https://cloudprice.net/vm/Standard_NV6ads_A10_v5
- `NV36ads_A10_v5` $3.20/hr; `NC24ads_A100_v4` $3.63/hr; `NC40ads_H100_v5` $6.98/hr (East US, Aug 2026) — https://www.thundercompute.com/blog/azure-gpu-instances
- `NC4as_T4_v3` $0.526/hr on-demand, ~$0.18/hr spot — https://instances.vantage.sh/azure/vm/nc4ast4-v3
- NVads A10 v5 specs (1/6 GPU 4 GB → 2 GPUs 48 GB; GRID licence included) — https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/gpu-accelerated/nvadsa10v5-series
- Egress: 100 GB/month free, then $0.087/GB Zone 1 (first 10 TB); Front Door from $0.0825/GB + $35/month base — https://egresscost.com/azure/ · https://egresscost.com/azure/front-door-pricing/

**Mesh extraction**
- Guédon & Lepetit, *SuGaR*, CVPR 2024, arXiv:2311.12775 — https://github.com/Anttwo/SuGaR (~30 min typical, 20–45 min range, single GPU)
- Huang et al., *2D Gaussian Splatting* (TSDF fusion mesh extraction, 10–30 min) · *2DGS-Room*, arXiv:2412.03428
- Yu et al., *Gaussian Opacity Fields*, arXiv:2404.10772
- *2D-SuGaR*, arXiv:2605.00569

**Internal**
- `Ledge/Features/Simulate/Engine/SceneBuilder.swift` — `StageBodyComponent(objectID:)`, `StageArchitectureComponent(kind:)`, `Options.castShadows`
- `Ledge/Features/Simulate/Engine/EarthquakeSimulator.swift` — writes `entity.transform` per body; keyframes `[UUID: Transform]`
- `Ledge/Features/Simulate/Engine/SimulationView.swift` — `StageCameraState` (yaw/pitch/distance/target, ±80° pitch clamp)
- `project.yml` — `deploymentTarget: iOS "18.0"`
- `docs/research/camera-scan-arkit.md` — ARKit VIO pose is metric without LiDAR
- `docs/research/camera-scan-guidance.md` — coverage model and capture coaching
- `docs/research/camera-scan-paper.md` — why GaussianProperty is not the reconstruction answer
