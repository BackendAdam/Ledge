# Ledge — handoff

You are picking up a working iOS app and taking it somewhere new. Read the documents in this folder
in order. Do not skip §1 — most of the expensive mistakes available here are ones the codebase has
already made once and fixed.

---

## Where the project is

**Ledge** is a finished native iOS app. A user scans their room, watches a physically accurate
earthquake destroy it in 3D, and gets a report telling them which objects will hurt them and how to
secure them. 688 tests pass. Every screen is built. The seismic physics is grounded in published
earthquake engineering — Housner rocking-block theory, USGS ShakeMap intensity conversions, ASCE 7-22
floor amplification, FEMA E-74 risk scoring — and validated against closed-form solutions.

The app works today, on LiDAR iPhones, with untextured box geometry.

## Where it is going

Three changes, decided by the product owner:

1. **Anyone can use it.** Today scanning requires LiDAR, which means iPhone Pro only. The user should
   be able to record a video on any phone — or upload one they already have.
2. **It should look real.** The 3D room is currently untextured boxes. It should be a photorealistic
   reconstruction of the user's actual room. Gaussian splatting is the leading candidate.
3. **The whole room should shake.** Right now the furniture moves on a static stage. Walls, floor and
   camera should move too, so it reads as an earthquake rather than as objects sliding around.

And the architectural bet enabling all three: **move the heavy work to a cloud GPU.** Video uploads,
a GPU server reconstructs and simulates, the result comes back to the phone. The owner is provisioning
Azure and needs a concrete shopping list.

## The documents

| Read | Document | What it is |
|---|---|---|
| 1st | `01-CURRENT-STATE.md` | What exists, how to build it, the frozen physics core, and **ten silent bugs already found and fixed — do not reintroduce them** |
| 2nd | `CLOUD-PIPELINE.md` | The decided cloud architecture: models, services, data contract, Azure resources, costs, build plan, and the feasibility gate that must pass before anything is built |
| 3rd | `../CAMERA-SCAN.md` | The on-device LiDAR-free design, decided and unbuilt. Still relevant: the phone must capture well even if reconstruction moves to the cloud |
| reference | `../research/` | The underlying research notes — design language, RoomPlan, RealityKit, seismic science, vision/LLM, camera scanning, and the cloud investigation under `research/cloud/` |
| reference | `../SPEC.md` | The original 4,100-line implementation spec. Screens are numbered `S-01`…`S-21` throughout the codebase and this is where those are defined |
| reference | `wip-camera-scan/` | ~30 Swift files from a stopped on-device implementation. **Not in the build.** Kept for reference only; treat as a sketch, not as code to resume |

## The rules

These are not stylistic preferences. Each one has a scar behind it.

1. **`Core/Model`, `Core/Physics`, `Core/Seismic` and `Core/Risk` are frozen.** Hundreds of tests pin
   them and they are the app's actual value. Whatever the cloud returns must be converted into the
   existing `ScannedRoom` type, not the other way round.
2. **The analytic solver decides; the renderer shows.** The rigid-block ensemble produces the verdict.
   No visual engine — however impressive — becomes the source of truth for whether an object falls.
   If the pretty simulation and the report disagree, the app has lied to someone about their safety.
3. **Metric scale is not negotiable.** Every mass, every threshold and every verdict is built on real
   dimensions in metres. A room reconstructed 15% too small produces a confidently wrong safety
   verdict, which is worse than no verdict. Whatever pipeline you build must prove its scale and
   state its error.
4. **Never hide uncertainty.** The app publishes its friction variance, its mass ranges and its
   reasoning. A camera-scanned room is less accurate than a LiDAR one, and it must say so — in the
   UI, in the report, and in the band it reports.
5. **Prove it before you build on it.** The feasibility gate in `CLOUD-PIPELINE.md` exists because the
   expensive failure mode here is building a frontend on a reconstruction pipeline that turns out not
   to work on real rooms. Run the spike first.
6. **Never edit `Ledge.xcodeproj`.** It is generated from `project.yml`.

## Verify your starting point

```bash
cd /Users/adam/Documents/Projects/Ledge
./scripts/test.sh          # expect: 688 tests, 0 failures
./scripts/build.sh         # expect: ** BUILD SUCCEEDED **
```

If either fails before you have changed anything, stop and work out why — you are not starting from
where this document says you are.

## One thing to know about the paper

The owner was sent **arXiv:2412.11258** twice, once directly and once inside a third-party spec called
HazardTwin. It is *GaussianProperty*, and the honest verdict — argued in full in `../CAMERA-SCAN.md`
§1 — is that it solves a different problem. It labels materials on an *already reconstructed* Gaussian
scene; it builds no geometry and recovers no scale, which is precisely the gap here. Its mass
estimates are also roughly 160% typical error against the app's existing ±30%.

One idea from it is worth taking: multi-view voting, where the same object is classified from several
angles and agreement raises confidence. That belongs in `Core/Understanding`, and a walk-around video
produces those views for free.

Say this to the owner plainly rather than quietly not using the paper.
