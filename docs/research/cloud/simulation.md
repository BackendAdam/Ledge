# Cloud simulation: high-fidelity physics, photorealistic playback, and shaking the whole room

Research note. **No application code was written for this document.** Written 2026-08-02 against the
shipping app at `Ledge/Core/Seismic/`, `Ledge/Core/Risk/`, `Ledge/Features/Simulate/Engine/`, and
against `docs/research/camera-scan-paper.md`, `docs/research/camera-scan-arkit.md`,
`docs/research/science-seismic.md`.

---

## 0. Epistemic status — read this first

| Claim class | What it means here |
|---|---|
| **PROVEN (code)** | I read the source in this repository. It is ground truth about what the app does today. |
| **PROVEN (literature)** | A published, named, dated source says it. I cite it. It is not my measurement. |
| **INFERRED** | My reasoning from physics or from published numbers, applied to a case nobody has published. Labelled every time. |
| **ASSUMED** | A working assumption I could not verify. Flagged, with what would falsify it. |
| **NOT TESTED** | Nobody ran it. |

**Nothing in this document was benchmarked.** I did not install MuJoCo, PhysX, Newton, Rapier,
gsplat or PhysGaussian. I did not render a frame or step a solver. Every runtime, cost and quality
number below that is not a direct quote from a cited source is an **inference**, explicitly marked,
and §9 gives the exact experiments that would turn each of them into a measurement. Two of those
experiments (§9.1, §9.2) are gating: if they fail, the recommendation in this document changes.

**Confidence in the headline recommendations:**

| Recommendation | Confidence | Why |
|---|---|---|
| Analytic solver stays the source of truth (§6) | **Very high** | Follows from published rocking-block/physics-engine benchmarking (§1.2) plus the app's own architecture. Would need a surprising engine result to overturn. |
| World-fixed frame + d'Alembert forces + moving camera (§5) | **Very high** | Exact classical mechanics, not a judgement call. The only open question is the camera transfer function, which is a taste parameter. |
| Rigid-proxy + rigid-splat-transform hybrid (§4) | **High** | This is what every shipping system does (Isaac Sim NuRec, GaussGym). The maths is elementary and exact. The artefacts are real and enumerated. |
| PhysGaussian / MPM-on-Gaussians is not a product path (§3) | **High** | Wrong physical model for the phenomenon, per-object setup cost, manual material parameters admitted by the authors. |
| MuJoCo as the engine (§1) | **Medium-high** | Best fit on licence, Python, base-excitation ergonomics and contact model. But its soft-contact model may over-damp rocking exactly as RealityKit does — **this is the single most important thing to measure (§9.1)** and I have not measured it. |

---

## 1. Rigid-body engines at quality

### 1.0 The reframe that decides this section

The instinct is "GPU server, therefore GPU physics engine". That instinct is wrong here, and getting
it wrong costs a lot of infrastructure complexity for nothing.

**PROVEN (code):** a Ledge scene is one room. `SimulationScenario.bodies` is a `[BodySpec]` built
from the scanned objects; a realistic room is 10–40 free rigid bodies. `GroundMotion` runs at
`dt = 0.005` (200 Hz) for `duration ≈ 30 s` (`AccelerogramSynthesizer.Parameters`,
`strong + 12.0 s`).

**INFERRED:** 40 bodies for 30 s at a 10 kHz physics rate is 300,000 steps of a ~40-body scene. This
is a *small* simulation by any modern standard. GPU-parallel engines (MJX, Newton, Genesis, Isaac
Lab) exist to run **thousands of copies of a scene in parallel** for reinforcement learning. Running
one copy on them is their worst case — the MuJoCo documentation states outright that **"MJX-JAX can
be 10x slower than MuJoCo" for single instances**, because it is "designed for thousands or tens of
thousands of scenes in parallel"
([MJX docs](https://mujoco.readthedocs.io/en/stable/mjx.html)).

So: **the physics is not the expensive part. The rendering is.** That reorders the selection
criteria from "GPU throughput" to "contact fidelity, licence, and how easy it is to script from
Python". It also argues for **decoupling physics from rendering into two services** (§7), which is
cheaper, more debuggable and independently scalable.

The one thing that *would* want GPU: running the visual simulation for all 20 ensemble realisations
rather than one. That is a "maybe later" (§6.4), and even then 20 copies is trivially parallelised
across CPU processes.

### 1.1 The comparison

Legend for contact quality: this is the ability to hold a stack of boxes still, and to let a tall
box rock on a corner without artificially bleeding energy. **These two are in tension** — the
regularisation that makes stacks quiet is the same regularisation that kills rocking.

| Engine | Contact model & stacking | Friction fidelity | Determinism | Kinematic floor on an accelerogram | GPU | Licence | Python |
|---|---|---|---|---|---|---|---|
| **MuJoCo 3.x (C)** | Convex-optimisation solver with **soft, regularised** contacts (`solref`/`solimp`). Stacks are extremely stable but *compliant* — bodies sink slightly and creep. Docs are explicit: *"gradual contact slip cannot be avoided because the solver is not trying to prevent slip in the first place"* ([Computation](https://mujoco.readthedocs.io/en/stable/computation/index.html)). **This is the risk (§9.1).** | Best of the list. **Elliptic** friction cone (not just pyramidal) when using the elliptic solvers, plus native **torsional and rolling** friction via `condim` 1/3/4/6 and a 3-vector `friction` attribute. Directional (2-axis) anisotropy is not native — see note below. | Deterministic run-to-run for a fixed binary + hardware. Not guaranteed bitwise across compilers/SIMD paths. Controllable if we pin the container image and the VM SKU. | Not needed — use the frame trick (§5). Supported anyway via **mocap bodies** (`mjData.mocap_pos`/`mocap_quat`, "kinematic, massless bodies whose pose is directly prescribed"). Base excitation is **one line**: set `model.opt.gravity`. | MJX (JAX) and MuJoCo Warp. Neither needed here. | **Apache-2.0** | **Best in class.** Official `mujoco` pip package, MJCF XML model format, trivial programmatic model construction. |
| **NVIDIA PhysX 5.5** | TGS Soft solver; the most battle-hardened stacking solver in existence (it is what shipped in Unreal/Unity for a decade). SDF collision for non-convex shapes. Excellent with enough position iterations. | Coulomb with patch friction, two tangent directions with persistent anchors, static/dynamic pair with combine modes. No native anisotropy for rigid bodies. | Documented as deterministic **for the same binary and the same scene construction order**. CPU and GPU results differ; GPU results can differ across GPU architectures. | First-class kinematic actors (`setKinematicTarget`). `PxScene::setGravity` per step for the frame trick. | Yes — full GPU rigid bodies. GPU kernel source open-sourced under **BSD-3 in April 2025** ([Phoronix](https://www.phoronix.com/news/NVIDIA-OSS-PhysX-Flow-GPU)). | **BSD-3-Clause** | **Weak.** No official Python binding. Realistically you reach it through Isaac Sim, which is a tens-of-GB container and an RTX GPU dependency. |
| **Isaac Sim 6.0 / Isaac Lab 3.x** | It is a *platform*, not an engine — PhysX or Newton underneath, plus USD, the RTX renderer, and **NuRec Gaussian-splat rendering as a GA feature** (Isaac Sim 6.0 GA 4 June 2026, [radiancefields.com](https://radiancefields.com/nvidia-s-isaac-sim-6.0-ships-with-nurec-gaussian-splatting)). | Inherits PhysX or Newton. | Inherits. | Yes. | Required. | Mixed (NVIDIA licences across the Omniverse stack — needs a legal read, do not assume). | Good Python, huge dependency. |
| **Newton 1.0** (Linux Foundation; NVIDIA + Google DeepMind + Disney Research) | Released **March 2026**, transitioning from the Sept-2025 beta. Multiple solvers: **MuJoCo Warp** (primary rigid backend), Kamino, **VBD** for cloth/cables/volumetric deformables, an SDF collision library, and hydroelastic contact. Rigid contact quality is inherited from MuJoCo Warp, so the same soft-contact caveat applies. | Inherits MuJoCo's. | Not stated in the repo. GPU float reduction ordering makes bitwise determinism hard in general. | Supported. | Yes — built on Warp; requires NVIDIA GPU (Maxwell+, driver 545+). macOS is CPU-only. | **Apache-2.0** (docs CC-BY-4.0) | Python 3.10+, single API for rigid + cloth + deformables. |
| **Genesis** | Broad: rigid, MPM, SPH, FEM, cloth, in one Python API. | Reasonable. | Not established. | Supported. | Yes. | Apache-2.0 | Very good. |
| **Bullet 3 / PyBullet** | The engine with the most published *rocking-block* precedent (§1.2). But SimBenchmark found **"significant position-level drift"**, and development has been slow for years. | SimBenchmark rated Bullet's **friction simulation as the most accurate** of the five engines it tested. | Weak across platforms. | Supported. | Partial/legacy. | Zlib | Excellent (`pybullet`). |
| **Rapier 0.32** (Rust) | Impulse-based. 2025 shipped **manifold reduction capping contacts at 4 per manifold** and a **"simplified 3D friction model"** for a 25% speedup — both are accuracy-for-speed trades. Dimforge's own **2026 goals** are *"improving Rapier's features and accuracy for robotics"* and *"a new, more accurate constraints solver"* inspired by MuJoCo ([Dimforge](https://dimforge.com/blog/2026/01/09/the-year-2025-in-dimforge/)). | Simplified. | **Best of the list.** The `enhanced-determinism` feature gives cross-platform bitwise determinism on IEEE-754-strict targets including WASM. | Supported. | In development (rust-gpu, 2026 goal). | Apache-2.0 | Thin community binding; Rust-first. |
| **Jolt** | Best-in-class stacking stability among game engines; "handles difficult stacking scenarios that cause jitter in Bullet and is less prone to energy gain". Strong cross-platform determinism guarantees. | Game-grade Coulomb. | Very strong (identical results across Windows/Linux/macOS with matched compiler flags). | Supported. | No. | MIT | C++ only; community bindings. |

**Note on anisotropic Coulomb friction.** The brief asks whether these engines do "proper Coulomb
friction with anisotropy". Honest answer: **none of them do direction-dependent sliding friction
natively for rigid bodies, and Ledge does not need it.** `FrictionDatabase.FrictionPair` is a
**scalar** static/kinetic pair (PROVEN — code, `FrictionDatabase.swift:78–87`), the seismic
literature Ledge is built on uses a scalar μ, and `RigidBlockSolver`'s Newmark sliding integration
is one-dimensional. What *is* worth having, and what MuJoCo alone gives natively, is **torsional
friction** — a heavy dresser slewing about its vertical axis on carpet is a real and visible
behaviour that a pure 3-DOF contact model cannot produce.

### 1.2 The finding that matters most: physics engines are bad at rocking

**PROVEN (literature).** There is a small, directly relevant body of earthquake-engineering work
that benchmarks general-purpose physics engines against Housner's closed-form rocking solution and
against shake-table experiments — the exact question Ledge cares about.

- Bullet (via Blender) and Vortex have been used to simulate free and forced rocking of isolated and
  stacked rigid blocks, **calibrated against Housner's analytical equations** across aspect ratios
  ([*Discontinuum rocking of rigid masonry macro-blocks using physics engines*](https://www.sciencedirect.com/science/article/pii/S2352012425018429), Journal of Building Engineering, 2025 — abstract only; the full text is paywalled and I did **not** read it).
- The consistent finding across this literature: physics engines *"typically provide faster, albeit
  less precise, predictions"* than DEM, and matching Housner requires **very large solver iteration
  counts** — published work trials **1,000, 5,000 and 10,000 iterations** for different block sizes,
  versus the 4–20 that game-quality engines use by default.
- Damping choice dominates: *"stiffness proportional Rayleigh damping provides greater benefits in
  terms of accuracy and parametric stability at the cost of higher computation time"*
  (Galvez et al., *Damping considerations for rocking block dynamics using the DEM*).

**This corroborates what Ledge already discovered empirically.** `OutcomeReconciler.swift:9–12`
states, as a fact about the shipping app: *"The engine is known to over-damp rocking and therefore
under-predict overturning."* That is not a RealityKit-specific defect. It is the generic behaviour
of a regularised contact solver applied to a corner-pivot problem, and **there is no reason to
assume MuJoCo, PhysX, Rapier or Newton will be different by default.**

**Consequence:** moving to a better engine improves the *visuals*. It does **not** license moving the
verdict into the engine (§6). And the very first thing to build on the server is not a pipeline —
it is the Housner benchmark harness (§9.1).

### 1.3 Recommendation

**MuJoCo 3.x via the official `mujoco` Python package, single scene, CPU, small timestep, elliptic
friction cone, Newton solver.**

Reasons, in order of weight:

1. **Base excitation is one line.** `model.opt.gravity = [-a_x(t), -(g + a_y(t)), -a_z(t)]` is the
   *exact* d'Alembert transformation (§5.2), applied uniformly to every body with mass and to
   nothing else. This is not a hack; it is the correct formulation and it happens to be free.
2. **The best contact model on the list for this problem**: elliptic cone rather than a pyramidal
   approximation, plus torsional and rolling friction. The pyramidal cone gives direction-dependent
   friction magnitude — a box slides more easily along a cone edge than a face — which for a
   toppling-vs-sliding threshold study is a *systematic bias*, not noise.
3. **Apache-2.0**, no GPU dependency, ~200 MB container, millisecond cold start. For a per-request
   cloud job billed by the second, this matters more than peak throughput.
4. **Best Python ergonomics by a wide margin.** Building a 40-body room from `[BodySpec]` is
   constructing an MJCF XML string or using `mujoco.MjSpec`. There is no C++ build step, no USD, no
   scene graph to learn.
5. **A clean upgrade path**: MuJoCo Warp / Newton 1.0 use the same model format and largely the same
   semantics. If we later want 20 ensemble realisations rendered, or cloth, or deformables, we move
   the same MJCF onto Newton without redesigning.

**Runner-up, and when to pick it instead:** if it turns out (§9.1) that MuJoCo's soft contacts cannot
be tightened enough to reproduce Housner rocking within tolerance at an acceptable timestep, switch
to **PhysX 5 via Isaac Sim**, accept the container weight, and get NuRec splat rendering in the same
process as a consolation prize. Do not switch to Rapier or Jolt for this — they are excellent game
engines and their solvers are optimised for exactly the properties (few iterations, reduced
manifolds, simplified friction) that make rocking wrong.

**On HazardTwin's choice of Rapier:** wrong for this application, and the clearest error in that
proposal. Not because Rapier is bad — it is very well engineered and its determinism story is the
best here — but because its maintainers' own published 2026 roadmap says the solver is not yet
accuracy-grade for robotics, and 2025's headline improvements were explicit accuracy-for-speed
trades. When the deliverable is a physical claim about someone's bedroom, you do not pick the engine
whose authors say "we're going to make it more accurate next year".

---

## 2. Beyond rigid bodies: what is worth doing and what is a trap

Ranked by *perceived realism gained per engineering day*, with the verdict-safety implications
stated. INFERRED throughout — this is judgement, not measurement.

### Do these

**1. More rigid bodies. (Highest value on this list, by a distance.)**
Books on shelves, picture frames, a laptop on a desk, bottles on a counter. These are *just more
boxes*. Twenty extra bodies is nothing to the solver. Books spilling off a shelf is the single most
recognisable "yes, that is an earthquake" image, and unlike curtains it is genuinely
hazard-relevant.
*Verdict safety:* the analytic ensemble has no per-book model, so these must be **visual-only and
labelled as illustrative**, OR given a defensible one-line analytic criterion (contents of an open
shelf move when floor acceleration exceeds μ·g·n, which is `RigidBlockSolver`'s own sliding
initiation condition applied to a generic small object). Prefer the second — it is three lines and
it keeps the "everything the user sees came from Track A" rule intact.

**2. Drawers and cabinet doors as joints.**
A prismatic joint per drawer, a hinge per door, with a latch modelled as a joint limit that releases
above a threshold acceleration. Cheap in MuJoCo (`slide` / `hinge` joints, `limited="true"`).
Cabinets emptying themselves is FEMA E-74 canon and it is exactly the kind of hazard the report
should be talking about. High value, genuinely informative.

**3. Cables and tethers.**
A lamp cord going taut, a TV's power cable. MuJoCo **spatial tendons** with a maximum length do this
natively at essentially zero cost, and the visual payoff (an object jerking to a stop at the end of
its cord) is large.
*Verdict safety:* a tether changes the dynamics of the object it restrains. The safe rule: tethers
carry **zero force until after the object's analytic failure time `t*`**, after which they can only
influence where it lands, never whether it fell. `DisplayContract.expectedFailureTimeS` already
carries `t*` (PROVEN — code).

**4. Debris, dust and motion blur — in the renderer, not the simulator.**
Plaster dust, a haze layer, per-frame motion blur by accumulating 4–8 sub-frame renders. Zero
physics risk, zero verdict implications, and motion blur additionally **hides most of the splat
artefacts in §4.5**. Very high value per day.

### Maybe

**5. Pre-fractured breakage — for *mesh* objects only.**
Do **not** run a fracture simulation. Author 3–8 Voronoi shards per breakable object offline, and at
the instant of impact swap the intact body for the shard set. The trigger already exists in Track A:
`ObjectRisk.impactEnergy` and `ConsequenceBreakdown.breakage` are computed today (PROVEN — code,
`RiskEngine.swift`). Runtime cost ≈ nil.
NVIDIA Blast is the obvious library (open source, github.com/NVIDIAGameWorks/Blast) but it is
overkill; offline Voronoi in Blender/Houdini into a static asset is simpler.
**The catch, and it is a real one:** in a *photorealistic splat* scene there are no meshes to
pre-fracture. Shattering a splat cloud produces confetti, not glass. Options are (a) hide the object
and play a particle burst + audio under motion blur, which reads as breaking at 30 fps, or (b)
render the shards as conventional CG glass meshes, which will look like CG dropped into a photo.
Both are compromises. **State this limitation in any product copy about "watch your mirror break".**

**6. Real-time fracture (Blast runtime, FEM).** Trap. GPU cost, a tuning nightmare, and it adds
literally zero information to the verdict — the report already knows the mirror breaks.

### Skip

**7. Cloth / curtains.** The technology is there (MuJoCo `flex`, Newton's VBD solver, XPBD), a
curtain is 20×30 vertices and cheap to step. But: curtains are not a hazard, they contribute nothing
to the report, and — decisively — **in a splat reconstruction the curtain is baked into the static
scene and separating it is a hard segmentation problem in its own right.** This is the textbook
"looks amazing in the demo, costs a week, opens a new artefact class" feature. Skip for v1.

**8. Fluids (fish tank, water heater, SPH/MPM).** Trap. Expensive, rare, and a boiler's hazard is
that it topples and breaks its gas line — which is a rigid-body event the app already models
(`hasRegulatoryOverride` exists precisely for unstrapped water heaters, PROVEN — code).

**9. Deformables in general.** A sofa cushion squashing. Nobody will notice, and it costs a solver.

---

## 3. PhysGaussian and MPM-on-Gaussians: blunt verdict

**Paper:** Xie, Zong, Qiu, Li, Feng, Yang, Jiang, *PhysGaussian: Physics-Integrated 3D Gaussians for
Generative Dynamics*, arXiv:2311.12198, submitted 20 Nov 2023, v3 15 Apr 2024, **CVPR 2024**.
Project page https://xpandora.github.io/PhysGaussian/.

**What it does.** It runs a custom Material Point Method directly on the 3D Gaussian kernels, so the
simulated particles and the rendered primitives are the same objects — the authors' "what you see is
what you simulate" principle. No meshing, no tetrahedral cage, no embedding. Elastic solids, metals,
non-Newtonian fluids, granular media. It is elegant and the demos are excellent.

**Verdict for Ledge: do not build on it. Not now, not as a stretch goal.** Five independent reasons,
any two of which would be sufficient.

**3.1 It is the wrong physical model for the phenomenon.**
Furniture toppling is a rigid-body contact problem whose entire behaviour is set by a **corner
pivot** and **Coulomb friction at a plane**. `RigidBlockSolver` is built on exactly this: rotation θ
about a trailing bottom corner, the impact restitution `r = 1 − (3/2)sin²α` from angular-momentum
conservation about the *new* corner (PROVEN — code, `RigidBlockSolver.swift:20–50`). MPM resolves
contact through a fixed background Eulerian grid; a sharp corner pivot is precisely the feature it
smears out at cell resolution. You would be replacing a model validated against closed-form
solutions with a continuum approximation that is **structurally worse at the one thing the product
depends on**.

**3.2 The material parameters are guesses, and the paper says so.**
Limitations section, verbatim: *"In our framework, the evolution of shadows is not considered, and
**material parameters are manually set**."* The automation story for that is GaussianProperty
(arXiv:2412.11258) — which `docs/research/camera-scan-paper.md` §1.4 already dismantled: its mass
estimates have an **absolute percentage error of 1.609**, i.e. typically off by ~160%, versus
Ledge's catalogue-clamped density priors with an explicit ±30% band. Feeding 160%-wrong Young's
moduli into an MPM solver and calling the output a hazard assessment is not defensible.

**3.3 The per-object setup cost is large and per-object.**
To simulate one object with PhysGaussian you need: (a) its splats segmented out of the scene;
(b) **internal filling** — voxelise the opacity field, threshold it, and fill the hollow interior
with particles at `diag(r_p², r_p², r_p²)`, `r_p = (3V_p⁰/4π)^(1/3)`; (c) material parameters;
(d) boundary conditions; and (e) — critically — **the anisotropy regulariser
`L_aniso = mean_p max{max(S_p)/min(S_p), r} − r` must have been applied during 3DGS training**, not
after, or elongated kernels produce visible artefacts under deformation. That last one is a
constraint on the *reconstruction* stage that has to be decided before you know whether you want
MPM. See §4.5 — it is worth doing anyway.

**3.4 The performance numbers are for one object in a unit cube.**
Reported FPS from the paper: **30 FPS (plane, von Mises plasticity), 25 FPS (toast, fixed corotated
elasticity), 36 FPS (jam, Herschel–Bulkley)**, on a *24-core i9-10920X + RTX 3090*, with the
simulation domain normalised to a unit cube. A room with 20 filled objects at true room scale, with
object-object and object-wall contact, is a different order of problem, and **no number for it is
published anywhere I could find**. INFERRED: minutes per second of simulated time, plus hours of
per-room setup. That is 30–60× the entire compute budget for a video.

**3.5 It is incompatible with the verdict contract.**
`DisplayContract` + `OutcomeReconciler` work because a rigid body has a well-defined tilt, a
well-defined displacement, and a well-defined overturning moment `m·g·b` against which a corrective
torque can be **hard-capped at 35%** (PROVEN — code,
`DisplayContract.maxAllowedAssistFraction = 0.35`). That cap is the whole legitimacy argument for
the visual track. There is no analogous bound for a continuum particle cloud. Adopt MPM and you lose
the ability to say "the visuals cannot contradict the report", which is the app's most important
property.

**3.6 The field itself has not solved this.**
The follow-on literature is still per-object demos: I-PhysGaussian (arXiv:2602.17117), GaussianFluent
(arXiv:2601.09265), PhysTwin (arXiv:2503.17973), Gaussian Swaying (arXiv:2512.01306). The most
scene-level of them, **RAF: Scene-Level Heterogeneous Physics Simulation with 3D Gaussian Splats**
(CVPR Findings 2026, https://visual-ai.github.io/raf/), couples MPM/SPH/PBD/rigid/articulated
solvers through a unified particle set and is the closest thing to what PhysGaussian-at-room-scale
would need — and **publishes no runtime numbers at all**, which is itself informative. Code at
github.com/Visual-AI/RAF; licence not stated on the project page.

**What to do instead:** §4. The hybrid gets, in my estimate, ~95% of the visual benefit at ~1% of
the cost and risk, and it preserves the verdict contract exactly.

---

## 4. The hybrid that actually ships: rigid proxies driving splat groups

### 4.1 Evidence that this is the shipping answer

Not my invention, and not a compromise — it is what every production system does:

- **GaussGym** (arXiv:2510.15352, open source): 3D Gaussian Splatting used as *"a drop-in renderer
  within vectorized physics simulators such as IsaacGym"*, hitting **>100,000 environment steps/s
  across 4,096 robots at 640×480 on a single RTX 4090**. Physics on proxies; splats for pixels.
- **NVIDIA Isaac Sim 6.0 / NuRec** (GA 4 June 2026): reconstructed splat scenes are ordinary USD
  assets, with *"light interaction between splat scenes and mesh content"* and GPU physics — i.e.
  splats as the environment, meshes as the dynamics.
- **VR-GS** (SIGGRAPH 2024, arXiv:2401.16663) uses the same idea one step further for *deformable*
  objects: a tetrahedral cage per segmented Gaussian group, driven by XPBD, with a two-level
  embedding so kernels follow a smoothed average of surrounding tetrahedra rather than a single one.
  For **rigid** motion the cage collapses to a single transform and the maths below is exact.

### 4.2 The pipeline

```
3DGS room reconstruction (trained WITH the anisotropy regulariser — §4.5)
   └─ per-splat instance segmentation → S_o for each object o, plus S_static
        └─ gravity-aligned OBB fitted to each S_o  ⇒ the rigid proxy
             │   (this OBB is the same thing as RawObject/Extents — no new model)
             ├─ MuJoCo: 40 boxes + static room, base excitation via opt.gravity
             │     └─ per body b, per frame f:  (R_bf, t_bf)
             └─ renderer: transform S_o's splats by (R_bf, t_bf); leave S_static alone
                   └─ gsplat rasterise → 900 frames → NVENC → mp4
```

The renderer never learns anything about physics. It consumes a table of rigid transforms.

### 4.3 The maths — and why translating the means is not enough

A 3DGS primitive *i* is `(μ_i, q_i, s_i, α_i, {c_i,ℓm})`: mean, unit quaternion, per-axis scales,
opacity, spherical-harmonic colour coefficients. Its 3D covariance is

```
Σ_i = R_i S_i S_iᵀ R_iᵀ ,      R_i = R(q_i),  S_i = diag(s_i)
```

(this reparameterisation is the standard 3DGS one). Under a rigid body motion `x ↦ T x + t` with
`T ∈ SO(3)`:

**Mean** — trivial:
```
μ' = T μ + t
```

**Covariance** — a Gaussian's covariance transforms by congruence:
```
Σ' = T Σ Tᵀ = (T R)(S Sᵀ)(T R)ᵀ
```
so in the stored parameterisation you leave the scales alone and **left-multiply the rotation**:
```
R' = T R          ⇔          q' = q_T ⊗ q          (Hamilton product)
s' = s
```
No eigendecomposition needed. This is exact and costs one quaternion multiply per splat.

**If you skip this and only translate the means, you get a specific, ugly failure.** A wardrobe
rotating 90° about its bottom edge keeps every one of its ellipsoids at its original world
orientation. 3DGS training produces very elongated, surface-aligned "needle" kernels; after the
rotation those needles no longer lie in the surface, so the wardrobe's faces turn into a field of
crossing slivers, its silhouette loses its anti-aliasing, and every specular highlight is wrong.
It is immediately, obviously broken. **Rotate the covariance.**

**Opacity** — invariant under rigid motion. `α' = α`.

**Spherical harmonics** — this is the part people get wrong. The SH encode a view-dependent colour
`f(d)` as a function of a **world-space** view direction. Rotating the body must rotate that
function with it. Two equivalent implementations:

*(a) Rotate the query direction (recommended).* At render time, for splats belonging to body *b*,
evaluate the **unmodified** SH coefficients at the direction expressed in the body's rest frame:
```
d_world = normalize(μ' − c_cam)
d_local = T_bᵀ d_world
colour  = SH_eval({c_ℓm}, d_local)
```
Exact, one 3×3 matvec per splat, no new maths. Requires the rasteriser to let you supply view
directions or a per-splat rotation — with `gsplat` the practical route is to pre-rotate the
directions in torch and pass precomputed colours, or to pass per-group rotations into a small kernel
patch.

*(b) Rotate the coefficients (needed only if you must export a static per-frame `.ply`).* Real SH of
degree ℓ transform under rotation by the real Wigner-D matrix:
```
c'_ℓ = D^ℓ(T) c_ℓ ,   D^ℓ ∈ ℝ^{(2ℓ+1)×(2ℓ+1)}
```
`D⁰ = 1` (the DC term is rotation-invariant). `D¹` is `T` itself **up to the real-SH basis ordering**
— 3DGS's degree-1 coefficients are ordered `(y, z, x)`, not `(x, y, z)`; get that permutation wrong
and the colours smear in a way that looks like a lighting bug. `D²`, `D³` come from the
Ivanic–Ruedenberg recursion. Cost: a block-diagonal 16×16 matvec per colour channel per splat per
frame. Do not do this unless you have to.

**Do not** strip SH to degree 0 for moved objects as a shortcut. Glossy surfaces — a TV, a lamp
shade, a varnished table — lose their shine and visibly become matte the moment they start moving,
which draws the eye to exactly the objects you want to look real.

**Non-rigid / scaled proxies.** If a proxy is *scaled* to fit rather than rigidly placed, the
transform is a general `A` and `Σ' = A Σ Aᵀ` is no longer expressible with the original `S`. You then
need a 3×3 symmetric eigendecomposition per splat to recover `(R', S')`. Avoid: fit the proxy to the
splats, never rescale the splats to the proxy.

### 4.4 Implementation notes

- Precompute rest-pose local coordinates **once**: `μ_local = R_rest⁻¹(μ − c_rest)`,
  `q_local = q_rest⁻¹ ⊗ q`. Then per frame `μ'(t) = c(t) + R(t) μ_local`,
  `q'(t) = q_R(t) ⊗ q_local`. Per frame this is ~10 flops/splat.
- At 1.5 M splats × 900 frames that is ~1.4 G ops of transform work — negligible next to the
  **per-frame depth sort**, which you cannot avoid anyway because the camera moves every frame
  (§5).
- In `gsplat` this is torch tensor arithmetic over the means/quats/scales tensors, gathered by a
  fixed per-splat integer label. Roughly 20 lines. No CUDA authoring.
- **The proxy's pivot must be derived from the splats, not from a catalogue mesh.** If the OBB's
  bottom face is 3 cm above the actual splat floor contact, the wardrobe rotates about a point in
  mid-air and its base scythes through the floorboards. Fit the OBB to the opacity-weighted splat
  means, and snap its bottom face to the floor plane.

### 4.5 Artefacts at the moving/static boundary — ranked by how much they will hurt

**1. The baked shadow left behind. (Worst. No cheap complete fix.)**
The wardrobe's cast shadow and its ambient-occlusion darkening are baked into the *floor's and
wall's* splats, because 3DGS bakes appearance and shadows into the radiance field — *"the colors are
'baked in' from the original camera capture"*. Move the wardrobe and its shadow stays behind as a
dark rectangle on the floor. Mitigations, cheapest first: (i) motion blur and 20 s of violent camera
motion hide a startling amount; (ii) render a **screen-space contact shadow** for the moved object at
its new position, so at least it has *a* shadow that follows it — the eye tracks the presence of a
shadow far more than its correctness; (iii) the research-grade fix is Deep Gaussian Shadow Maps
(arXiv:2601.01660) or a relightable decomposition (Relightable 3D Gaussian) — both are a project in
themselves. **Do (i) + (ii) and accept the residual.**

**2. The hole revealed behind the object.**
Splats behind and beneath the wardrobe were never observed, so when it moves you see black, or
floaters. The literature fix is 3D inpainting: Inpaint360GS (WACV 2026, arXiv:2511.06457), 3D-GIMP
(arXiv:2607.20789), GOR-IS (arXiv:2605.00498), and a benchmark of single-step methods
(arXiv:2605.30987). Reported findings worth knowing: **reconstruction-based inpainters beat
generative diffusion on 3D consistency**, and **initialising a scene from scratch beats finetuning
an existing one**. All of that is a whole pipeline stage with real cost.
**Cheap fallback that is probably enough:** fill the occluded volume with low-opacity splats coloured
by the mean of the surrounding visible splats, heavily blurred. It reads as "a shadowed recess" and
in a fast-moving shot it is invisible. Do this first; only build real inpainting if §9.4 says it
looks bad.

**3. Hollow interiors, revealed on rotation.**
A 3DGS reconstruction of a bookcase is a **shell**. Rotate it 90° and you look inside an empty shell
and out the far side, or you see paper-thin geometry. This is exactly what PhysGaussian's internal
filling exists to solve, and the cheap version of it is worth stealing even though we are rejecting
the rest of the paper: voxelise the object's opacity field, threshold it, fill interior voxels with
isotropic splats coloured by the nearest surface splat. Half a day of work.
**This is not optional for any object that ends up on its side**, which in an earthquake is most of
the interesting ones.

**4. Segmentation bleed at the object boundary.**
Splats within a few centimetres of the contact are ambiguous. Assign a floor splat to the wardrobe
and you get a shard of floorboard flying through the air; assign a wardrobe splat to the floor and
the wardrobe leaves a ghostly skin behind. Mitigations: erode the object mask in 3D by ~1–2 cm
before assigning; then give the eroded shell a **soft membership weight** `w ∈ [0,1]` and blend
(`slerp` the rotation, `lerp` the translation, and fade `α → 0` over the shell). The blend is not
physical, and I would state that in the code comment, but it looks much better than a hard cut.

**5. Needle-splat streaking under rotation.**
Elongated kernels are only correct from the viewpoints they were trained on. Rotate them and they
smear. **The fix is at training time, not render time**: apply PhysGaussian's anisotropy regulariser
`L_aniso = mean_p max{max(S_p)/min(S_p), r} − r` during 3DGS optimisation, with `r` around 3–5.
**This is a hard requirement that the reconstruction document must know about**, because it cannot be
retrofitted. It is the single most valuable thing PhysGaussian contributes to this project, and it is
one term in a loss function.

**6. Popping between the moving and static sets.** Do not allow it: instance labels are fixed at
`t = 0` and never change during the run.

**The global mitigation, stated plainly.** The deliverable is 20–30 seconds of violent motion, at
30 fps, on a phone screen. Every artefact above is dramatically more visible in a still frame than
in the video. Budget accordingly: fix 2, 3 and 5 properly, do the cheap version of 1, live with 4,
and add per-frame motion blur — which both improves the shot and hides the rest.

---

## 5. Shaking the room itself

### 5.1 The two candidate formulations

Let `X` be an inertial frame. The ground translates by `u_g(t)` (no rotation). Write `a(t) = ü_g(t)`,
the accelerogram.

**Option A — world fixed, d'Alembert forces on free bodies, camera moves.**
Work in the ground-relative frame `r = x − u_g(t)`. Because the frame translates *without rotating*,
there are **no Coriolis and no centrifugal terms** — the transformation is exact, not an
approximation. Newton's law for a free body becomes:

```
m r̈ = F_contact + m g − m a(t)
```

and since gravity is also a uniform body force, the two fold into a single **effective gravity**:

```
g_eff(t) = g − a(t)     i.e.     g_eff = ( −a_x(t),  −(g + a_y(t)),  −a_z(t) )
```

The floor and walls are **static** in this frame. The furniture moves because of `−m·a(t)`.

**Option B — inertial world, kinematic room dragged along `u_g(t)`, camera fixed.**
Keep the world inertial. Make floor + walls a kinematic body whose pose follows `u_g(t)`. Free
bodies feel only gravity and contact.

Both are the same physics, exactly. They differ in cost, numerical behaviour, and how the verdict
relates to them.

### 5.2 Which is correct, which is cheaper, which looks better

| | Option A (world fixed, inertial forces) | Option B (translate the room) |
|---|---|---|
| **Correctness** | Exact for translational base motion. | Exact. |
| **Cost** | One global gravity vector per step. `model.opt.gravity` in MuJoCo, `PxScene::setGravity` in PhysX. **Zero extra.** | Every wall/floor collider gets a new transform every step → broadphase update for the whole room every frame. |
| **Numerics** | Resting contacts are genuinely resting. Warm-starting, contact persistence and friction anchors all behave. | **This is the problem.** At the app's own reference record (PGA 0.319 g, PGV ≈ 33 cm/s, `science-seismic.md:229`) the floor sweeps at up to ~0.33 m/s while oscillating up to 25 Hz. Resting contacts break and reform, friction anchors reset, penetration recovery shoves bodies as the floor sweeps into them. This is the classic "moving kinematic platform under a resting stack" failure and it produces jitter and spurious drift. |
| **Verdict compatibility** | **`RigidBlockSolver` is already written in this frame.** Housner's equation as implemented is `θ̈ = −p²[sin(α·sgn θ − θ) + (a/g)·cos(α·sgn θ − θ)]` (PROVEN — code, `RigidBlockSolver.swift:40`) — that `a` is base acceleration in the ground-relative frame. Same frame, same forcing, same numbers. | Same physics, but now the analytic and visual tracks are expressed in different frames, and every comparison in `OutcomeReconciler` (tilt, net displacement) has to be re-expressed. Free bug surface for no benefit. |
| **Rendering** | The room does not move in world space, so **the camera must move** for the shake to be visible. §5.3. | The room moves in world space, so a fixed camera sees the shake with no extra work. This is Option B's only genuine advantage — and §5.3 shows the camera has to be modelled properly anyway, at which point the advantage evaporates. |
| **Already shipped** | **Yes.** `EarthquakeSimulator.step` applies `−m·a(t)` to every dynamic body (`EarthquakeSimulator.swift:324–333`) and folds `a_y` into `PhysicsSimulationComponent.gravity` (`:378–383`). PROVEN — code. | No. |

**Recommendation: Option A, unambiguously.** Correct, exactly equivalent, free, numerically far
safer, in the same frame as the analytic solver, and it is a **port** of the existing RealityKit
implementation rather than a redesign. In MuJoCo it is a single assignment per step and it
simultaneously handles the vertical component that the app currently handles separately.

**One honest caveat.** Option A's exactness depends on the base motion being **pure translation**. If
Ledge ever models ground or building *rotation* (torsional response, storey rocking), the fictitious
force field stops being uniform and you need per-body Euler, Coriolis and centrifugal terms. Nothing
in the app models that today (`GroundMotion` is three translational components: `ax`, `ay`, `az` —
PROVEN, code). Note it and move on.

### 5.3 Making the room *look* like it is shaking: the camera

In Option A the room is static in the render frame, so the shake has to come from camera motion.
There is a right way to do this, and it is not "add a camera-shake effect".

**The physical question: what does a person in the room actually see?**

- A camera **rigidly bolted to the wall** moves exactly with the ground. In the ground-relative frame
  it is *stationary*. The room looks rock-steady and only the free objects move. This is what real
  earthquake CCTV footage looks like — and it is extremely credible precisely because of that.
- A camera **held in a hand, or an eye in a head**, is a mass on a compliant support. It **lags** the
  ground. That relative motion is what makes handheld earthquake footage look like the room is
  shaking violently.

So the correct model of "the room shakes" is: **the camera is a damped oscillator excited by the same
accelerogram.** Let `z(t)` be the camera's displacement *relative to the ground*:

```
z̈ + 2ζωₙ ż + ωₙ² z = −a(t)
```

integrated at the same 200 Hz as the record. **In the ground-relative render frame, the camera's
position is exactly `z(t)` added to its nominal pose.** No other term. Suggested parameters, which
are taste with a physical shape: `fₙ = ωₙ/2π ≈ 1.5–3 Hz`, `ζ ≈ 0.15–0.30` for handheld;
`z(t) ≡ 0` for the bolted-camera look.

**Three reasons this is better than any ad-hoc shake:**

1. **It is the same machinery the app already trusts.** The ASCE 7-22 floor-amplification model
   Ledge uses is an SDOF response to base motion. This is the same equation with different
   constants.
2. **It automatically avoids a real bug.** The naive approach — double-integrate `a(t)` to get
   `u_g(t)` and translate the camera by it — **drifts**. `AccelerogramSynthesizer.baselineCorrect`
   removes the mean and the linear velocity trend so *velocity* ends at zero (PROVEN — code,
   `AccelerogramSynthesizer.swift:214–225`), but **displacement is not constrained** and will
   typically wander tens of centimetres over 30 s. The camera would slowly slide out through the
   wall. Standard strong-motion processing fixes this with a high-pass (4th-order Butterworth,
   corner ~0.1–0.2 Hz). **The SDOF response is inherently band-passed**, so the problem never arises.
   Use `z(t)`, not `u_g(t)`.
3. **The amplitude is derived, not guessed.** At the app's reference record (PGA 0.319 g), an SDOF at
   2 Hz / ζ=0.2 gives a peak relative displacement on the order of a few centimetres — INFERRED from
   the record's PGV ≈ 33 cm/s and PGD ≈ 10.9 cm (`science-seismic.md:229`); the exact value falls out
   of the integration and should be **measured, not assumed**.

**Add rotation, and treat it honestly as artistic.** For distant walls, camera *rotation* moves image
pixels far more than translation does: 1° of yaw shifts the image by ~1.8% of frame width at a 55°
horizontal FOV, whereas 5 cm of lateral translation at 3 m produces ~0.95°. Drive pitch/roll/yaw from
a second SDOF (`f ≈ 1–2 Hz`) with a gain set so peak rotation is ~1–3° at MMI VII. **Label this gain
as a tuned visual parameter in the code**, because unlike `z(t)` it is not derived from anything.

**Product note.** Offer both cameras as a toggle: *"security camera"* (bolted, `z ≡ 0`, steady frame,
furniture flying — reads as documentary evidence) and *"phone footage"* (handheld SDOF — reads as
lived experience). **The physics is bit-identical between them; only the camera transfer function
differs.** That is a free feature and a good one.

**Should the walls ever move on screen?** Only if you want a *building-response* effect — inter-storey
drift, where the room's ceiling moves relative to its floor. That is a different and larger claim
(it implies structural deformation) and Ledge does not model it. **Keep the walls rigid.** What the
user should see shaking is the *frame*, not the building.

---

## 6. Keeping the verdict and the video consistent

### 6.1 The rule stands: the analytic ensemble rules, the engine is reconciled to it

**PROVEN (code):** the current architecture is `RiskEngine` (20 realisations, ±25% friction
variability, per-realisation ground motion) → `ObjectRisk.dominantBehaviour` →
`DisplayContract.derive` → `OutcomeReconciler`, which applies a **saturating proportional
correction hard-capped at 35% of `m·g·b` and 35% of `μ_s·m·g`**, and which by design *"never applies
a righting torque: preventing a fall is a verdict, and verdicts are Track A's alone"*
(`OutcomeReconciler.swift:117–119`).

**Recommendation: do not move the source of truth into the engine, at any engine quality.** Four
reasons, in descending order of weight:

1. **The rocking-block literature says engines are not accurate enough** (§1.2), and matching Housner
   requires 10³–10⁴ solver iterations and careful damping calibration. That is a research project,
   not a product feature, and getting it wrong changes what a user is told about their bedroom.
2. **The verdict is a distribution, not a run.** `ObjectRisk.likelihood` is a probability of failure
   over 20 realisations; `behaviourDistribution` is a histogram. A single visual run is one sample
   from that distribution. Even a *perfect* engine can only ever show one sample, and the honest
   thing to show is the modal outcome — which is exactly what the contract already encodes.
3. **Determinism.** The report must be stable across re-runs and across server hardware. GPU engines
   are not bitwise deterministic — floating-point non-associativity plus non-deterministic thread
   reduction order makes it hard in general, and JAX's default TF32 on Ampere is a documented
   reproducibility hazard in `mujoco_playground`. If the engine ruled, the same room could get a
   different verdict after a fleet GPU upgrade. That is disqualifying.
4. **The 35% cap is the legitimacy argument, and it only works for rigid bodies with a defined
   overturning moment.** Keeping the analytic solver in charge is what keeps that argument available.

### 6.2 Three upgrades the cloud makes possible

The cloud does not change *who rules*. It removes three compromises the phone forced.

**(a) Store the real trajectory instead of reconstructing it.**
`DisplayTrajectory` documents its own deviation, verbatim: *"The spec assumes Track A stores a 100 Hz
per-body time history. `RigidBlockSolver.Result` does not expose one and `Core/` is frozen, so the
trajectory is **reconstructed** from the contract's Track A summary values … using the same shapes
the analytic solution produces"* (`DisplayContract.swift:192–200`). On a server there is no such
constraint. **Emit the actual `θ(t)` and `x(t)` per body per realisation from the solver.** The
reconciler then steers towards a true analytic trajectory rather than a `smoothstep` guess. Same 35%
cap; far less assist actually needed. This is the highest-value change in this section and it costs
almost nothing — the solver already computes those states, it just discards them.

**(b) Pick the ensemble realisation to render, do not synthesise an average.**
Today the contract is assembled from cross-realisation summary statistics: `dominantBehaviour` from
the ensemble, `t*` from the *unperturbed* run, `slidingDisplacement` a median (PROVEN — code,
`DisplayContract.derive`). Those come from different runs, so the rendered scene is a composite that
no single realisation produced, which is why the reconciler has to work as hard as it does.

Instead: **choose the single realisation `k*` whose per-object behaviour vector is closest to the
modal vector across all objects** (minimum Hamming distance over behaviours, ties broken by the L1
distance of slide/tilt to the ensemble medians). Render `k*`. Now:

- the shown run is a *real member of the ensemble* — internally consistent, no cross-object
  contradictions, physically possible as a whole;
- every `t*`, every displacement and every tilt comes from one coherent solve;
- it agrees with the report **by construction** rather than by correction;
- and the required assist should drop substantially.

INFERRED, not measured. §9.3 measures it.

**(c) Earn the right to lower the cap — never to raise it.**
With a server-grade engine and a small timestep, measure the **unassisted** engine outcome against
the analytic outcome across a corpus of rooms, and publish the confusion matrix (analytic ending ×
engine ending) plus median tilt/displacement error. If unassisted agreement exceeds ~90%, lower
`maxAssistFraction`. The constructor already clamps it (`min(max(f, 0), 0.35)`) so no caller can
widen it — keep that property (PROVEN — code, `DisplayContract.swift:93–94`). And **log every
saturation event per run** so degradation is observable in production, which `saturationCount`
already does on device.

### 6.3 The hard gate, and what to do when the engine and the verdict disagree

Two directions of disagreement, with different answers.

**Engine is *less* severe than the verdict** (contract says topples, engine leaves it standing even
with 35% assist). This is the dangerous one — the video would show a bookcase standing while the
report says it fell on the bed. Escalation ladder: (1) re-run that scene at a smaller timestep and
more solver iterations; (2) if still contradicting, **do not silently ship it** — the object must be
called out in the overlay with the verdict stated textually, and the divergence recorded on the
assessment. `DisplayContract.isSatisfied` already computes exactly this check at end of run
(PROVEN — code); the server needs to *act* on it rather than only change a caption.

**Engine is *more* severe than the verdict.** This is often not an error but a genuine capability the
analytic model lacks: `RigidBlockSolver` has **no object–object interaction**, so a falling bookcase
striking a table, and that table then tipping, is a real physical event the analytic track cannot
represent.

Recommended rule: **the engine may add secondary events; it may never remove a primary one.**
Object–object impacts, knock-on toppling and debris trajectories are allowed to appear, are logged,
and are presented with a clearly weaker epistemic label ("the simulation also showed…") — never
folded into the risk score. The more rigorous version, worth doing later, is to feed the impulse back
into the analytic solver as an additional forcing term on the struck object and let Track A decide,
which keeps the "everything the user is told came from Track A" invariant intact.

There is a bonus here: the engine can **validate** Track A's `endangers` / strike-zone reasoning. If
the engine's fallen bookcase lands somewhere the analytic strike-zone geometry did not predict, that
is a real signal about the strike-zone model, and it should be logged.

### 6.4 What must not change

- `DisplayContract.maxAllowedAssistFraction = 0.35` may be lowered on evidence, never raised.
- No righting torque, ever. The reconciler helps a fall along; it never prevents one.
- Every verb the user reads still originates in `DisplayContract.Ending.pastTense` /
  `presentTense`, i.e. in Track A.
- The analytic solver runs on the **same accelerogram realisation** that drives the engine. If the
  server ever regenerates the record for the visual run, the two tracks are simulating different
  earthquakes and every guarantee in this section is void.

---

## 7. Architecture, and what it costs

### 7.1 Two services, not one

```
[physics service]  CPU only.  MuJoCo + the analytic solver (port or FFI).
    in:   room geometry, BodySpec[], accelerogram, seed
    out:  contracts, per-body 60 Hz transforms, failure timeline, camera z(t)
    ~200 MB container, millisecond cold start, seconds of runtime

[render service]   GPU.  gsplat + the splat transform pre-pass + NVENC.
    in:   the splat scene, per-splat instance labels, the transform table
    out:  an mp4
    the transform table is the only interface; the renderer knows nothing about physics
```

Independent scaling, independent failure, and the expensive GPU box is busy for tens of seconds
rather than for the whole request. It also means the physics can run *first* and cheaply — so a
failed or contradictory run is caught before any GPU time is spent.

### 7.2 Cost — all INFERRED, none measured

**Physics.** 40 bodies, 30 s, at dt = 1e-4 → 300k steps. MuJoCo on one modern core: **INFERRED
5–30 s**, wall clock. On a general-purpose Azure VM (~$0.19/hr for a D4as_v5 class) this is
**well under $0.001 per room**. Even if it is 10× my estimate it is still under a cent.
*Falsifiable by:* §9.1's harness, which produces the number as a by-product.

**Rendering.** 30 s at 30 fps = 900 frames at 1080p. Room scans are typically 1–3 M Gaussians;
published figures put 3DGS at *"1080p at 30–100 fps on modern GPUs"* and an L40S-class card at
*"about 6 million Gaussians at interactive frame rates"*. INFERRED: **5–15 ms/frame → 5–15 s of GPU
for the raster**, plus the per-frame depth sort (which dominates and cannot be cached because the
camera moves), plus 4–8× sub-frame accumulation if motion blur is on. **Budget 30–120 s of GPU per
video**, plus ~2 s of NVENC.

**Azure, with a warning.** At an A10-class rate (published on-demand figures for
`Standard_NV36ads_A10_v5` range from ~$0.64/hr to ~$3.20/hr depending on source and region — the
spread is large enough that this must be checked directly against the Azure calculator, not taken
from here), 120 s of GPU is **$0.02–$0.11 per video**. Spot pricing is quoted at 70–82% off with 30 s
eviction notice, which suits a retryable batch job well.

⚠️ **Infrastructure warning that belongs in the Azure document:** the `NVadsA10_v5` series is being
retired, and Microsoft's named successor `NVads-v710` is **AMD Radeon Pro V710-based**. gsplat, 3DGRUT
and every CUDA rasteriser **will not run on it.** Plan on an NC-series SKU (`NC24ads_A100_v4`
~$3.67/hr, `NCads_H100_v5` ~$6.98/hr) or verify whether an L40S SKU is available in the target
region. **Confirm this before provisioning anything.**

**Bottom line:** compute is not the constraint. At single-digit cents per room the interesting costs
are reconstruction (a different document) and storage/egress of the video.

---

## 8. Evaluation of the HazardTwin proposal

Peer proposal: **VGGT → gsplat → SAM 3 → GaussianProperty → Rapier.**

| Stage | Verdict | Why |
|---|---|---|
| **VGGT** | **Wrong for Ledge; right for the upload path.** VGGT is feed-forward and impressive but produces **up-to-scale** point maps (established in `camera-scan-paper.md` §6). Ledge's live capture has ARKit VIO poses that are **metrically scaled by the IMU** (`camera-scan-arkit.md`), which is the hardest problem in monocular reconstruction, already solved, for free. Feeding VGGT instead **throws that away**. It *is* the right tool for the "user uploads a video shot on someone else's phone" path, where there is no IMU — but then scale must come from somewhere else and be labelled honestly. |
| **gsplat** | **Right. Agree.** Apache-2.0, maintained (nerfstudio-project/gsplat), fast, good Python. Use it. |
| **SAM 3** | **Right, with a legal caveat.** Released 19 Nov 2025; concept prompts, open-vocabulary detection, real-time video tracking. Released under the **SAM License**, described as permitting research *and* commercial use "with certain restrictions" — **that needs an actual legal read before shipping, not an assumption.** Lift per-splat labels from SAM 3 masks by multi-view voting — which is GaussianProperty's stage 4, the one idea `camera-scan-paper.md` §2.5 already identified as worth stealing. |
| **GaussianProperty** | **Wrong. Drop it.** Its output (ρ, E, ν) is only needed if you are doing MPM, and §3 says do not. Its mass estimates have **APE 1.609** versus Ledge's existing catalogue-clamped priors with an explicit ±30% band (`camera-scan-paper.md` §1.4). It costs ~5 min of A6000 per object plus dozens of VLM calls. It is strictly worse than what already ships. |
| **Rapier** | **Wrong for this.** See §1.1/§1.3. Great engine; the maintainers' own 2026 roadmap says the solver is not yet accuracy-grade, 2025 traded accuracy for speed twice, and it is Rust-first in an otherwise Python pipeline. MuJoCo is the better pick on contact model, licence, scripting, and base-excitation ergonomics. |

**What HazardTwin gets right:** the overall shape — video → splats → segment → proxy physics →
render — is exactly correct, and it is the same shape as §4. Credit where due.

**What it is missing entirely, and these are the parts that make it a product rather than a demo:**
the reference-frame question (§5), the verdict-consistency contract (§6), determinism, per-splat
covariance/SH transformation (§4.3), the boundary artefacts (§4.5), and any statement of what the
simulation is *for*. A pipeline that produces a plausible video of a room shaking is a demo. A
pipeline whose video provably cannot contradict a validated hazard assessment is a product.

---

## 9. What to measure first — the experiments that make this document true

Each has a pass condition. §9.1 and §9.2 are **gating**: if they fail, the recommendations change.

**9.1 The Housner rocking benchmark. (GATING. Build this before any pipeline.)**
Free-rocking decay of a single block, released at `θ₀ = 0.8α`, no base motion. `RigidBlockSolver`
gives the exact answer: `θ̇⁺ = r·θ̇⁻` with `r = 1 − (3/2)sin²α`. Instrument the engine to log the
angular velocity ratio across each impact, sweep aspect ratios α ∈ {5°, 10°, 15°, 20°, 30°} and
sizes, and sweep `solref`/`solimp`/`impratio`/timestep/solver.
*Pass:* measured `r` within ±10% of theory for at least three consecutive impacts, and the number of
impacts to rest within ±20% of analytic, at a timestep that keeps a 40-body 30 s run under ~60 s
wall clock.
*If it fails:* try PhysX 5 via Isaac Sim before accepting a permanently over-damped visual track; and
if nothing passes, the 35% assist cap stays exactly where it is and the reconciler does more work.

**9.2 The base-excitation equivalence check. (GATING.)**
Run one block under Option A (`opt.gravity = g − a(t)`) and under Option B (mocap floor following
`u_g(t)`), same record, same parameters, and diff the trajectories. Then compare both against
`RigidBlockSolver` on the same record.
*Pass:* A and B agree to within engine noise, and A tracks the analytic solution at least as well as
B does — which is what §5.2 predicts. *If A and B disagree materially, something is wrong with the
setup, not with the physics*, and that must be understood before proceeding.

**9.3 Ensemble-realisation selection.**
Implement §6.2(b) and measure the change in (i) mean assist torque as a fraction of the cap,
(ii) saturation event count per run, (iii) `isSatisfied` pass rate. Expect a large reduction. If
there is none, the hypothesis is wrong and the composite contract is fine as-is.

**9.4 Artefact severity, judged as video not as stills.**
Take one real splat room. Move one large object with the §4.3 transform. Render four variants: no
mitigation; + interior filling; + contact shadow; + motion blur. Watch all four at 30 fps on a
phone, not zoomed on a desktop. Rank the artefacts in §4.5 by *actual* visibility and re-prioritise
the fix list from the result rather than from my ordering.

**9.5 Render throughput.**
900 frames, 1080p, at 0.5 M / 1.5 M / 3 M Gaussians, with and without 4× motion blur, on the actual
Azure SKU. Produces the real cost number that replaces §7.2's inference.

**9.6 Determinism.**
Same input, same container, 10 runs, same VM: assert bitwise-identical transform tables. Then repeat
on a different VM of the same SKU, and on a different SKU. Record what changes. This determines
whether the transform table can be cached and whether a re-run can be trusted to reproduce a report.

---

## 10. References

**Papers**
- Xie et al., *PhysGaussian: Physics-Integrated 3D Gaussians for Generative Dynamics*, CVPR 2024, arXiv:2311.12198 (v1 20 Nov 2023, v3 15 Apr 2024) — https://arxiv.org/abs/2311.12198 · https://xpandora.github.io/PhysGaussian/
- Jiang et al., *VR-GS: A Physical Dynamics-Aware Interactive Gaussian Splatting System in Virtual Reality*, SIGGRAPH 2024, arXiv:2401.16663
- *RAF: Scene-Level Heterogeneous Physics Simulation with 3D Gaussian Splats*, CVPR Findings 2026 — https://visual-ai.github.io/raf/ · https://github.com/Visual-AI/RAF (licence not stated)
- *GaussGym: An open-source real-to-sim framework for learning locomotion from pixels*, arXiv:2510.15352
- *3DGUT: Enabling Distorted Cameras and Secondary Rays in Gaussian Splatting*, CVPR 2025, arXiv:2412.12507 · https://github.com/nv-tlabs/3dgrut
- *Inpaint360GS*, WACV 2026, arXiv:2511.06457 · *3D-GIMP*, arXiv:2607.20789 · *GOR-IS*, arXiv:2605.00498 · *Benchmarking Single-Step Inpainting for Multi-Object 3DGS*, arXiv:2605.30987
- *Animated 3DGS Avatars in Diverse Scenes with Consistent Lighting and Shadows* (Deep Gaussian Shadow Maps), arXiv:2601.01660 · https://miraymen.github.io/dgsm/
- *Discontinuum rocking of rigid masonry macro-blocks using physics engines: analytical, numerical and experimental benchmarking*, J. Building Engineering 2025 — https://www.sciencedirect.com/science/article/pii/S2352012425018429 **(abstract only — full text paywalled, NOT read)**
- Galvez et al., *Seismic rocking simulation of unreinforced masonry parapets and façades using DEM*, EESD 2022, doi:10.1002/eqe.3641; and *Damping considerations for rocking block dynamics using DEM*
- Xu et al., *GaussianProperty*, arXiv:2412.11258 — evaluated and rejected in `docs/research/camera-scan-paper.md`

**Engines and docs**
- MuJoCo — https://mujoco.readthedocs.io/en/stable/computation/index.html · https://mujoco.readthedocs.io/en/stable/mjx.html · https://mujoco.readthedocs.io/en/latest/mjwarp/ — Apache-2.0
- Newton 1.0 — https://github.com/newton-physics/newton (Apache-2.0; Linux Foundation; NVIDIA + Google DeepMind + Disney Research; GA March 2026) · https://blogs.nvidia.com/blog/newton-physics-engine-openusd/
- NVIDIA PhysX 5 — https://nvidia-omniverse.github.io/PhysX/ ; GPU source open-sourced under BSD-3, April 2025 — https://www.phoronix.com/news/NVIDIA-OSS-PhysX-Flow-GPU
- Isaac Sim 6.0 / NuRec (GA 4 June 2026) — https://radiancefields.com/nvidia-s-isaac-sim-6.0-ships-with-nurec-gaussian-splatting · https://docs.isaacsim.omniverse.nvidia.com/6.0.0/physics/newton_physics.html
- Rapier — https://rapier.rs/docs/user_guides/rust/determinism/ · 2025 review & 2026 goals: https://dimforge.com/blog/2026/01/09/the-year-2025-in-dimforge/ — Apache-2.0
- Genesis — https://github.com/Genesis-Embodied-AI/genesis-world ; benchmark critique: https://stoneztao.substack.com/p/the-new-hyped-genesis-simulator-is
- SimBenchmark (RaiSim / Bullet / ODE / MuJoCo / DART) — https://leggedrobotics.github.io/SimBenchmark/ — **authored by RaiSim's developers; read with that in mind**
- Jolt Physics — https://github.com/jrouwe/JoltPhysics — MIT
- NVIDIA Blast — https://github.com/NVIDIAGameWorks/Blast
- gsplat — https://github.com/nerfstudio-project/gsplat — Apache-2.0
- SAM 3 — https://ai.meta.com/blog/segment-anything-model-3/ (19 Nov 2025, SAM License — **needs legal review**)

**Internal**
- `Ledge/Core/Seismic/RigidBlockSolver.swift` — Housner rocking, Newmark sliding, the ground-relative frame
- `Ledge/Core/Seismic/AccelerogramSynthesizer.swift` — Clough–Penzien filtered Jennings-enveloped record, 200 Hz, baseline correction (velocity only)
- `Ledge/Core/Risk/RiskEngine.swift` — the 20-realisation ensemble
- `Ledge/Features/Simulate/Engine/DisplayContract.swift` — the contract, the 35% cap, the documented trajectory-reconstruction deviation
- `Ledge/Features/Simulate/Engine/OutcomeReconciler.swift` — the saturating corrective controller
- `Ledge/Features/Simulate/Engine/EarthquakeSimulator.swift:324` — d'Alembert base excitation, already shipping
- `docs/research/camera-scan-paper.md` — GaussianProperty and monocular scale
- `docs/research/camera-scan-arkit.md` — ARKit VIO gives metric poses without LiDAR
- `docs/research/science-seismic.md:229` — reference record: 31.18 s, PGA 0.3188 g, PGV ≈ 33.4 cm/s, PGD ≈ 10.9 cm
