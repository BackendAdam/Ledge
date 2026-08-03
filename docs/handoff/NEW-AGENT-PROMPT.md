# Prompt for a fresh agent

Copy everything below the line into a new session started in
`/Users/adam/Documents/Projects/Ledge`.

---

I'm picking up an existing iOS app called **Ledge** and extending it with a cloud GPU pipeline.
Everything you need to understand the project is already written down in the repository — start by
reading it rather than exploring the code at random.

**Read these first, in this order, in full:**

1. `docs/handoff/00-START-HERE.md` — where the project is, where it's going, and the six rules that
   must not be broken
2. `docs/handoff/01-CURRENT-STATE.md` — what exists, how to build and test it, the frozen physics
   core, and ten silent bugs already found and fixed
3. `docs/handoff/CLOUD-PIPELINE.md` — the decided cloud architecture: models, services, the data
   contract, the Azure resources to create, cost model, ordered build plan, and the feasibility gate
4. `docs/CAMERA-SCAN.md` — the on-device LiDAR-free capture design (decided, unbuilt)

Reference material, read as needed rather than upfront: `docs/research/` (design language, RoomPlan,
RealityKit physics, seismic science, vision/LLM, camera scanning, and `research/cloud/` for the cloud
investigation), and `docs/SPEC.md` for the screen inventory — screens are numbered `S-01`…`S-21`
throughout the codebase.

**Verify your starting point before changing anything:**

```bash
./scripts/test.sh     # expect 688 tests, 0 failures
./scripts/build.sh    # expect ** BUILD SUCCEEDED **
```

**The goal.** Today Ledge scans a room with RoomPlan (LiDAR, so iPhone Pro only) and renders it as
untextured boxes. We want three things:

1. Anyone can use it — record a video on any phone, or upload one they already have
2. The room looks real — a photorealistic reconstruction, not boxes
3. The whole room shakes during the simulation — walls, floor and camera, not just the furniture

The enabling bet is moving the heavy work to a cloud GPU: video uploads, a GPU server reconstructs
and simulates, the result comes back to the phone. I'm provisioning Azure and need to know exactly
what to create.

**How I want you to work:**

- **Run the feasibility gate in `CLOUD-PIPELINE.md` before building anything.** The expensive failure
  here is building a frontend on a reconstruction pipeline that turns out not to work on real rooms.
  Prove video → metric 3D → objects → stable simulation first, on a real test video, and write up the
  result with a GO / CONDITIONAL GO / NO-GO before writing product code.
- Treat `Core/Model`, `Core/Physics`, `Core/Seismic` and `Core/Risk` as frozen. Whatever the cloud
  returns gets converted into the existing `ScannedRoom` type.
- The analytic rigid-block solver decides what happens; renderers only show it. If the video and the
  report ever disagree, the app has lied to someone about their safety.
- Metric scale is not negotiable and must be measured, not assumed. State the error you achieve.
- Never hide uncertainty — a camera-scanned room is less accurate than a LiDAR one and must say so.
- Test what you build, and test the numbers rather than that the code runs.
- Use agents and workflows freely for research and parallel implementation.

Start by reading the four handoff documents, then tell me your plan and what you need from me
(Azure resources, credentials, a test video) before you begin.
