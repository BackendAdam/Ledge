# Azure infrastructure for the Ledge cloud reconstruction pipeline

**A provisioning shopping list, not a survey.**

Written 2026-08-02. Prices retrieved the same day.

---

## 0. Epistemic status — read this before you trust any number below

This document mixes three kinds of claim. They are tagged inline as **[PRICED]**, **[DOC]** and
**[EST]**, and the tag means exactly this:

| Tag | Meaning | How much to trust it |
|---|---|---|
| **[PRICED]** | I queried the **Azure Retail Prices API** (`https://prices.azure.com/api/retail/prices`) directly on 2026-08-02 and read the number out of the JSON. | High. This is a measurement of Azure's own published list price. It is *not* what you will pay if you have an EA, MACC, credits, or a startup offer. |
| **[DOC]** | Stated in Microsoft Learn documentation or an official Azure blog, which I read. | Medium-high. Microsoft's docs are frequently stale by one release. Regions and quota defaults change monthly. |
| **[EST]** | My estimate, derived from published benchmarks plus arithmetic. | **Low to medium. Treat as a hypothesis to be measured, not a fact.** |

**Nothing in this document was executed.** I did not create an Azure resource, run a container,
train a Gaussian splat, or time a job. Every runtime figure — GPU-minutes per room, cold-start
seconds, per-room cost — is **[EST]**. The *unit prices* are solid; the *quantities* are guesses.

The single biggest source of error in this document is **how many GPU-minutes one room takes**.
Everything downstream of that is arithmetic. My anchor is the gsplat paper's measured 19.39 min for
30k iterations on MipNeRF360 scenes on an A100 [DOC]; I assume a phone-captured room at ~15k
iterations is roughly half that. **Measure this on day one.** If it is 40 minutes rather than 10,
every cost figure here is 4× too low.

Second biggest: I have assumed the Azure Container Apps consumption-GPU replica is billed for the
**full** workload profile allocation (24 vCPU / 220 GiB for A100), not for the smaller `cpu`/`memory`
you request in the container spec. Two independent sources support this [DOC], and it triples the
effective hourly rate, so it matters enormously. **Verify it in Azure Cost Management after your
first job** — filter to the `Standard vCPU Active Usage` and `Standard Memory Active Usage` meters
and divide by the seconds you ran.

Third: I have **not verified by execution** that Azure Container Apps *Jobs* (as opposed to Apps)
can use a serverless GPU workload profile. The docs' own page description says "use GPUs with apps
**and jobs**" and Microsoft's blog says the portal shows the GPU checkbox when creating a Container
App **Job** [DOC]. I believe it works. Prove it with a 30-line `nvidia-smi` job before you build
anything on it.

---

## 1. The answer in one page

Region: **West US 3**. Same GPU price as East US, cheaper blob storage, and the only region that has
*both* serverless GPU (A100 + T4) *and* Dedicated GPU workload profiles, so you have an upgrade path
without a migration. [PRICED] + [DOC]

| Thing | Create this | Why |
|---|---|---|
| Uploads | **Storage account** (StorageV2, Standard_LRS, Hot) — container `uploads` | Phone PUTs the video with a short-lived user-delegation SAS |
| Results | Same storage account — container `results` | Splat + object JSON + preview |
| Queue | **Storage Queue** `jobs` on the same account | One message = one room. Service Bus is overkill at this volume |
| GPU compute | **Azure Container Apps** environment (workload-profiles type) + a `Consumption-GPU-NC24-A100` profile + an **event-driven Container Apps Job** with an `azure-queue` KEDA scale rule | True scale-to-zero, per-second billing, no VM to babysit, no Kubernetes |
| API | **Azure Container Apps** app on the default Consumption profile, `minReplicas: 0` | Mints SAS, accepts job submissions, reports status |
| Images | **Azure Container Registry**, Basic tier | $5/mo. Upgrade to Premium only if you *measure* image pull hurting |
| Model weights | Blob container `weights`, pulled at container start | Keeps the image under 4 GB |
| Push | **APNs directly** from the worker, p8 key in **Azure Key Vault** | Free. Notification Hubs' free tier also works but is another moving part |
| Auth | Apple **App Attest** → your API → **user-delegation SAS** minted with the API's **managed identity** | No secret ever ships in the app; no storage account key exists anywhere |
| Secrets | **Azure Key Vault** + managed identity | |

**Recommended GPU: `Consumption-GPU-NC24-A100` (NVIDIA A100 80 GB) on Azure Container Apps.**

That is *not* because you need an A100. **You do not.** A 24 GB L4/L40S/A10-class card is the right
hardware for this workload and would cost a third as much. But Azure's serverless GPU offering has
exactly two options — T4 (16 GB, Turing, 2018) and A100 (80 GB) — and there is no L4, L40S, or A10
in it. Given that binary choice, A100 wins on total cost per room because it finishes ~4× faster
and the fixed vCPU/RAM tax dominates the bill either way. See §4 for the full argument.

**Per-room cost: ~$1.75** [EST]. **Monthly at 100 rooms: ~$187** [EST]. Full model in §7.

**If you are not committed to Azure, read §8 first.** Modal or RunPod will cost you roughly
$0.50–$1.10 per room and about a day of setup instead of a week, and GCP Cloud Run's serverless L4
is a strictly better hardware fit than anything Azure sells serverlessly. That is an honest finding,
not a dodge; the full Azure answer follows regardless.

---

## 2. What the workload actually is

You need this to size anything, so let me state my model of the job explicitly. Correct it where I
have it wrong; the numbers below all flow from it.

**Input per room** [EST, from `camera-scan-guidance.md` which specifies a ~60–90 s capture walk and
≥40 keyframes]:
- One 60–90 s video, 1080p30, HEVC, ~10–20 Mbps → **75–225 MB**, call it **150 MB**.
- A JSON/binary sidecar of **ARKit metric camera poses**, intrinsics, and gravity vector — a few
  hundred KB. This is the crown jewel: per `camera-scan-arkit.md`, ARKit VIO pose is metric on a
  non-LiDAR iPhone because the IMU supplies scale. Shipping poses with the video removes
  structure-from-motion from the server pipeline entirely on the happy path.

**Server pipeline** [EST — this is my reading of the intended pipeline, not a spec I was given]:

| Stage | GPU? | A100 minutes [EST] |
|---|---|---|
| Demux, decode, keyframe selection (200–400 frames) | NVDEC / CPU | 0.5 |
| Pose sanity-check; VGGT fallback only if ARKit poses are missing or bad | Yes | 0–2 |
| **3DGS training (gsplat, ~15k iters, 200–400 images)** | **Yes** | **8–12** |
| Segmentation (SAM 2/3) + per-object Gaussian assignment | Yes | 1.5–3 |
| Collision proxy extraction, mass/material priors, packaging (SOG compression) | Mixed | 1.5 |
| **Total wall clock** | | **~12–19, call it 15** |
| **Total billed (incl. cold start)** | | **~16.5** |

**Peak VRAM: I estimate 10–14 GB** for 3DGS training on a room-scale scene at 1–1.6 MP, plus 4–6 GB
for SAM if it runs concurrently (don't run it concurrently — run it as a second stage) [EST].

That number is the whole ballgame for SKU selection:

- **16 GB (T4) is tight but probably workable** if you stage the pipeline and never hold two models
  resident. It will occasionally OOM on a large room.
- **24 GB (L4 / A10 / ¼ RTX PRO 6000) is comfortable and is what this workload wants.**
- **80 GB (A100) is 5× more VRAM than you need.** You are buying it for throughput and because
  Azure will not sell you the middle option serverlessly.

**Output per room** [EST]:
- Gaussian splat, SOG-compressed. PlayCanvas measured 4M Gaussians → 42 MB in SOG, i.e. ~10.5
  bytes/Gaussian [DOC]. A room is 0.8–1.5M Gaussians → **10–16 MB**.
- Object manifest, colliders, hazard findings JSON: **< 1 MB**.
- Optional preview MP4: **3–6 MB**.
- **~20 MB total.** This matters: it means egress is nearly free until you are at thousands of
  rooms per month.

---

## 3. GPU SKUs and current prices

All prices **[PRICED]** from the Azure Retail Prices API on **2026-08-02**, `armRegionName=eastus`,
Linux, pay-as-you-go, USD. Spot is the current *published* spot rate, which moves; treat it as
indicative. "LowPri" is the Low-Priority meter used by Azure Batch.

I verified that `westus3` on-demand prices are **identical** to `eastus` for every family below.
`westus` (not West US 3) is ~30% more expensive for Container Apps GPU — do not confuse the two.

### 3.1 The families you asked about

| VM size | GPU | GPU VRAM | vCPU | RAM GiB | On-demand $/hr | Spot $/hr | LowPri $/hr |
|---|---|---|---|---|---|---|---|
| **NC T4 v3** |||||||
| `Standard_NC4as_T4_v3` | 1× T4 | 16 GB | 4 | 28 | **0.526** | 0.153 | 0.105 |
| `Standard_NC8as_T4_v3` | 1× T4 | 16 GB | 8 | 56 | **0.752** | 0.218 | 0.150 |
| `Standard_NC16as_T4_v3` | 1× T4 | 16 GB | 16 | 110 | 1.204 | 0.349 | 0.241 |
| `Standard_NC64as_T4_v3` | 4× T4 | 64 GB | 64 | 440 | 4.352 | 1.262 | 0.870 |
| **NVadsA10 v5** (fractional A10) |||||||
| `Standard_NV6ads_A10_v5` | ⅙ A10 | 4 GB | 6 | 55 | 0.454 | 0.084 | 0.091 |
| `Standard_NV12ads_A10_v5` | ⅓ A10 | 8 GB | 12 | 110 | 0.908 | 0.168 | 0.182 |
| `Standard_NV18ads_A10_v5` | ½ A10 | 12 GB | 18 | 220 | 1.600 | 0.296 | 0.320 |
| **`Standard_NV36ads_A10_v5`** | **1× A10** | **24 GB** | 36 | 440 | **3.200** | **0.591** | 0.640 |
| `Standard_NV36adms_A10_v5` | 1× A10 | 24 GB | 36 | 880 | 4.520 | 0.835 | 0.904 |
| `Standard_NV72ads_A10_v5` | 2× A10 | 48 GB | 72 | 880 | 6.520 | 1.205 | 1.304 |
| **NC A100 v4** |||||||
| **`Standard_NC24ads_A100_v4`** | **1× A100** | **80 GB** | 24 | 220 | **3.673** | **0.679** | 0.735 |
| `Standard_NC48ads_A100_v4` | 2× A100 | 160 GB | 48 | 440 | 7.346 | 1.358 | 1.469 |
| `Standard_NC96ads_A100_v4` | 4× A100 | 320 GB | 96 | 880 | 14.692 | 2.715 | 2.938 |
| **NCads H100 v5** |||||||
| `Standard_NC40ads_H100_v5` | 1× H100 NVL | 94 GB | 40 | 320 | **6.980** | 1.290 | 1.396 |
| `Standard_NC80adis_H100_v5` | 2× H100 NVL | 188 GB | 80 | 640 | 13.960 | 2.580 | 2.792 |
| **ND H100 v5** (multi-GPU training, InfiniBand) |||||||
| `Standard_ND96isr_H100_v5` | 8× H100 SXM | 640 GB | 96 | 1900 | **98.320** | 18.170 | 19.664 |
| `Standard_ND96is_H100_v5` | 8× H100 (no IB) | 640 GB | 96 | 1900 | 88.488 | 16.353 | — |
| **ND A100 v4** |||||||
| `Standard_ND96asr_v4` | 8× A100 40 GB | 320 GB | 96 | 900 | 27.197 | 5.983 | 5.439 |
| `Standard_ND96amsr_A100_v4` | 8× A100 80 GB | 640 GB | 96 | 1900 | 32.770 | 8.520 | 6.554 |
| **GB200 (for scale reference)** |||||||
| `Standard_ND128isr_NDR_GB200_v6` | GB200 NVL | — | 128 | — | 108.160 | 108.160 | — |

### 3.2 The family you did not ask about, which you should look at

Azure has quietly shipped **NCadsxl RTX PRO 6000 Blackwell Server Edition v6**, with SR-IOV
fractional GPU slices. This is the L40S-class option Azure never had. [PRICED] for the money,
[DOC] for the specs.

| VM size | GPU | GPU VRAM | vCPU | RAM GiB | On-demand $/hr | Spot $/hr |
|---|---|---|---|---|---|---|
| **`Standard_NC24lds_xl_RTXPRO6000BSE_v6`** | **¼ RTX PRO 6000** | **24 GB** | 24 | 72 | **1.130** | **0.209** |
| `Standard_NC36lds_xl_RTXPRO6000BSE_v6` | ¼ RTX PRO 6000 | 24 GB | 36 | 72 | 1.243 | 0.230 |
| `Standard_NC36ds_xl_RTXPRO6000BSE_v6` | ¼ RTX PRO 6000 | 24 GB | 36 | 132 | 1.442 | 0.266 |
| `Standard_NC72lds_xl_RTXPRO6000BSE_v6` | ½ RTX PRO 6000 | 48 GB | 72 | 132 | 2.440 | 0.451 |
| `Standard_NC144lds_xl_RTXPRO6000BSE_v6` | 1× RTX PRO 6000 | 96 GB | 144 | 264 | 5.500 | 1.016 |
| `Standard_NC288lds_xl_RTXPRO6000BSE_v6` | 2× RTX PRO 6000 | 192 GB | 288 | 516 | 11.000 | 2.033 |

`NC8lds_xl` ($0.55/hr, spot $0.11) and `NC16lds_xl`/`NC32lds_xl` also appear in the price feed but
are **not in the published size table** — presumably newer, smaller slices, possibly ⅛ GPU. Do not
plan around them without confirming they exist in your region.

**A ¼ RTX PRO 6000 at 24 GB Blackwell for $1.13/hr on-demand — or $0.21/hr spot — is the best
price/fit on Azure for this workload.** It is not available serverlessly (no Container Apps profile,
no Batch-native scale-to-zero); you would run it under Azure Batch or a VMSS. Note it appears to be
recent (public preview → GA transition blogs are dated 2026), so **check regional availability and
quota before designing around it**.

### 3.3 Serverless GPU on Azure Container Apps — the actual meters

This is the offering the recommendation rests on. **[PRICED]** from the Retail Prices API,
`Azure Container Apps` service, `eastus` (identical in `westus3`):

| Meter | Price | Per |
|---|---|---|
| `Standard NC A100 v4 GPU Usage` | **$0.000529** | GPU-second |
| `Standard NC T4 v3 GPU Usage` | **$0.000073** | GPU-second |
| `Standard vCPU Active Usage` | $0.000024 | vCPU-second |
| `Standard Memory Active Usage` | $0.000003 | GiB-second |
| `Standard vCPU Idle Usage` | $0.000003 | vCPU-second |
| `Standard Memory Idle Usage` | $0.000003 | GiB-second |
| `Standard Requests` | $0.40 | 1M requests |
| `Dedicated GPU Usage` (Dedicated profile, A100) | $4.4076 | GPU-hour |
| `Dedicated Plan Management` | $0.10 | hour — **only if you have a Dedicated profile** [DOC] |

**Free monthly grant** [DOC]: 180,000 vCPU-seconds, 360,000 GiB-seconds, 2M requests. Shared across
the whole subscription's Container Apps usage. It genuinely matters at 10 rooms/month and is noise
at 1,000.

**The trap.** The consumption-GPU workload profiles allocate a fixed slab per replica [DOC]:

| Profile | vCPU | Memory |
|---|---|---|
| `Consumption-GPU-NC24-A100` | 24 | 220 GiB |
| `Consumption-GPU-NC8as-T4` | 8 | 56 GiB |

and you are billed the vCPU-second and GiB-second meters on **that whole slab**, not on whatever
smaller `cpu`/`memory` you write in the container spec. A Microsoft Q&A answer confirms CPU+memory
runs "~$1.20/hr" for the T4 profile [DOC], which matches 8 × $0.0864 + 56 × $0.0108 = $1.296/hr
exactly. So:

| Profile | GPU $/hr | vCPU $/hr | Memory $/hr | **All-in $/hr** |
|---|---|---|---|---|
| `Consumption-GPU-NC24-A100` | 1.904 | 2.074 | 2.376 | **$6.354** |
| `Consumption-GPU-NC8as-T4` | 0.263 | 0.691 | 0.605 | **$1.559** |

**Two thirds of the A100 bill is CPU and RAM you will not use.** This is the single most important
cost fact in this document, and it is the one I am least certain of. Verify it on your first bill.
If it turns out you are billed only for the requested `cpu`/`memory`, the A100 path drops from
$6.35/hr to ~$2.42/hr (at 4 vCPU / 16 GiB requested) and per-room cost falls to about $0.67.

---

## 4. Which SKU this workload actually needs

**Honest answer: a 24 GB Ada/Ampere/Blackwell card — L4, L40S, A10, or ¼ RTX PRO 6000. Not an
A100. Not an H100. Never an ND-series box.** Nothing here trains a foundation model; the heaviest
op is 15k iterations of differentiable rasterisation over ~300 images, which is a memory-bandwidth
and small-kernel-launch workload that mid-tier cards handle well.

**H100 and ND-series are categorically wrong.** `ND96isr_H100_v5` is $98/hr, eight GPUs, and
InfiniBand for multi-node training. You would use 1/8th of one GPU. Do not request quota for it;
you will not get it, and you should not want it.

**So why does the recommendation say A100?** Because Azure's serverless GPU menu is T4 or A100, full
stop, and the fixed vCPU/RAM tax changes the arithmetic:

| Path | All-in $/hr | Est. minutes/room [EST] | **$/room** | Latency |
|---|---|---|---|---|
| ACA `Consumption-GPU-NC24-A100` | 6.354 | 16.5 | **$1.75** | Good |
| ACA `Consumption-GPU-NC8as-T4` | 1.559 | 55–70 (Turing, ~4× slower, no TF32/BF16, 16 GB) | **$1.43–1.82** | Poor; OOM risk |
| VM `NV36ads_A10_v5` spot, self-managed | 0.591 | 35–45 | **$0.35–0.44** | Good |
| VM `NC24lds_xl_RTXPRO6000BSE_v6` spot, self-managed | 0.209 | 20–28 | **$0.07–0.10** | Good |
| VM `NC24ads_A100_v4` spot, self-managed | 0.679 | 16.5 | **$0.19** | Good |

The T4 saves you **nothing** — it is a wash on cost and a disaster on latency, and 16 GB is a real
OOM risk for a room-scale splat. So on the serverless path, take the A100 and stop thinking about it.

The self-managed VM paths are **4–20× cheaper per room** but you build the scale-to-zero yourself.
The crossover is in §6.4: below roughly 500 rooms/month, that engineering is not worth your time;
above it, it obviously is.

**Do not chase the fractional NVadsA10 sizes** (`NV6ads`, `NV12ads`, `NV18ads`). They give you 4/8/12
GB of VRAM — under your working set — and they are vGPU profiles intended for virtual desktops, with
NVIDIA GRID licensing baked in and worse compute characteristics than the price suggests.

---

## 5. Quota reality

**Every new Azure subscription starts with zero GPU vCPU quota in every region.** [DOC] You cannot
deploy a single N-series VM until a quota request is approved. Plan for this to be your first
blocker, not your last.

### 5.1 The one piece of genuinely good news

> "Customers with enterprise agreements and pay-as-you-go customers have A100 and T4 quota enabled
> by default." — Microsoft Learn, *Using serverless GPUs in Azure Container Apps* [DOC]

If that holds for your subscription, **the recommended path needs no quota ticket at all.** That is
a substantial reason to prefer Container Apps over a VM-based design for a solo developer: it
sidesteps the entire quota gauntlet.

Caveat, and it is a real one: the same page *also* says "You must request GPU quotas to access
GPUs… via a customer support case." The two statements contradict each other. My reading is that
the default-enabled sentence is the newer one and the ticket path is the fallback when you need more
than the default. **Test this before anything else**: create the environment, add the profile, and
see whether it provisions. It costs nothing to find out.

### 5.2 The quota names you will actually need

**For Container Apps** [DOC] — all requested through Azure Quota Management System:

| Quota | Scope | Request type | Where to view |
|---|---|---|---|
| `Managed Environment Consumption NCA100 Gpus` | Environment | Manual (support ticket) | `az containerapp env list-usages` |
| `Managed Environment Consumption T4 Gpus` | Environment | Manual (support ticket) | `az containerapp env list-usages` |
| `Subscription NCA 100 GPUs` | Region | Integrated (portal) | Portal |
| `Managed Environment Consumption Cores` | Environment | Manual | CLI |
| `Managed Environment Count` | Region | Integrated | Portal |

Manual requests always generate a support ticket; "approval is often automated, but some requests
can take up to a few days" [DOC]. Integrated requests are "often approved within a few minutes"
unless they cross a threshold, in which case they escalate and add "up to a few days" [DOC].

Microsoft's own wording on the quota page is unusually reassuring and worth quoting:

> "Azure Container Apps is an at-scale service. Most all quota change requests are granted with
> exceptions only in limited circumstances." [DOC]

**For VMs** (only needed on the self-managed path): quota is measured in **vCPUs per family per
region**, not GPUs. The names you would request are e.g. `Standard NCADSA100v4 Family vCPUs`,
`Standard NVADSA10v5 Family vCPUs`, `Standard NCASv3_T4 Family vCPUs`. Spot has its *own separate
quota* (`Total Regional Spot vCPUs`) — having on-demand quota does not give you spot quota. Azure
Batch low-priority nodes use yet another quota.

### 5.3 How to submit a VM quota request

Portal → **Quotas** → **Compute** → filter by subscription + region + provider → find the family →
**Request increase** → enter the new vCPU limit and a business justification. Or:

```bash
# See what you have (0 on a new subscription)
az vm list-usage --location westus3 -o table | grep -i -E "NC|NV|ND"
```

### 5.4 Ease of approval, in order

Ranked by my reading of community reports and Microsoft's own guidance [DOC + inference — I have
not submitted these requests myself]:

1. **Container Apps serverless T4** — reportedly on by default for PAYG; smallest ask.
2. **Container Apps serverless A100** — same, and Microsoft's stated policy is to grant.
3. **NCasT4_v3 VM vCPUs** — the easiest VM family. Old hardware, plentiful, low unit cost.
4. **NVadsA10_v5 VM vCPUs** — usually straightforward; A10 is a VDI part, less AI-contended.
5. **Spot / low-priority vCPUs, any family** — often easier than on-demand, because Azure can
   evict you.
6. **NCadsA100_v4 VM vCPUs** — "hours to a couple of days" in ordinary regions; harder in
   contended ones.
7. **NCads/ND H100 v5** — "one to four weeks" in popular regions, frequently refused outright to
   new subscriptions. Don't.

### 5.5 Things that will get you denied

- **Sponsorship, Free Trial, MSDN/Visual Studio, or Microsoft-for-Startups credit subscriptions.**
  Multiple documented cases of repeated refusal specifically because of subscription type [DOC].
  **Use a real pay-as-you-go subscription with a credit card on it.** This is the single highest-
  leverage thing you can do to make quota approval work.
- **Requesting a capacity-constrained region.** Southeast Asia, and any region where a large
  customer has taken the inventory. West US 3, East US, and Sweden Central are the friendliest for
  serverless GPU.
- **Asking for a lot on day one.** Ask for one GPU's worth. Increase later; the second request from
  a subscription with real usage history is much easier than the first.

---

## 6. The concrete architecture

```
  iPhone
    │  1. POST /jobs        (App Attest assertion)
    ▼
  ACA App "api"  ── managed identity ──► Storage: get user-delegation key
  (Consumption, minReplicas 0)
    │  2. returns { jobId, uploadSas }
    ▼
  Blob: uploads/{jobId}/capture.mp4 + poses.bin     ← phone PUTs directly
    │  3. phone POSTs /jobs/{id}/complete
    ▼
  Storage Queue "jobs"  ──── KEDA azure-queue scaler ────┐
                                                          ▼
                             ACA Job "reconstruct"  (Consumption-GPU-NC24-A100)
                             minExecutions 0 / maxExecutions N
                                  │  reads video + poses
                                  │  pulls weights from Blob "weights"
                                  │  runs the pipeline
                                  ▼
                             Blob: results/{jobId}/scene.sog, objects.json, preview.mp4
                                  │
                                  ├──► APNs push (p8 key from Key Vault)
                                  └──► Table/Cosmos: job status row
    │
    ▼  4. phone GETs /jobs/{id} → { status, resultSas }
  iPhone downloads results (read-only SAS, or via Front Door)
```

### 6.1 Upload

**Azure Blob Storage**, StorageV2, **Standard_LRS**, **Hot** access tier, in West US 3. Containers:
`uploads`, `results`, `weights`. Enable a **lifecycle management rule** on `uploads` to delete blobs
after 7 days — source videos are the bulk of your storage and you almost never need them again.

Phone uploads **directly to Blob** with a SAS. Never proxy 150 MB videos through your API; you would
pay for the compute and the bandwidth and gain nothing.

Use **`Put Block` + `Put Block List`** (chunked) rather than a single `Put Blob`, so a dropped
cellular connection resumes instead of restarting. 4 MB blocks is a sane default.

### 6.2 Queue: Storage Queue, not Service Bus

**Storage Queue.** At your volume it is effectively free ($0.05 per 10k write operations [PRICED]),
lives in the storage account you already have, and KEDA's `azure-queue` scaler is the canonical
example in Microsoft's own event-driven-jobs tutorial [DOC].

**Service Bus** [PRICED: Standard = $0.0134/hr base + $0.50/M ops above 13M] buys you sessions,
topics/subscriptions, dead-lettering, scheduled delivery, and duplicate detection. You need none of
these to run one job per room. Storage Queue gives you visibility timeout and a dequeue count, which
is enough to build a poison-message path yourself in ten lines.

**Use Service Bus if and only if** you later fan a room out to multiple stages and need ordering
guarantees per room. That is a migration you can do in an afternoon.

### 6.3 Compute: the comparison you asked for

| Option | Scale to zero | Cold start [EST] | Ops burden for a team of one | Verdict |
|---|---|---|---|---|
| **ACA Job, Consumption-GPU** | **Yes, native, per-second billing** | 60–180 s (image pull + CUDA init + weight download) | **Lowest.** One `az containerapp job create`. No nodes, no schedulers, no Kubernetes. | **Recommended** |
| ACA App, Consumption-GPU | Yes, but it's an HTTP server; a 15-min request is an anti-pattern | Same | Low, but you fight ingress timeouts and liveness probes killing a busy replica | No |
| **AKS + GPU node pool + cluster autoscaler** | Yes, but node scale-from-zero is 3–7 min and you must install the NVIDIA device plugin, node autoprovisioning, and a job controller | 5–10 min | **Highest.** You now operate Kubernetes. Control-plane $0.10/hr for the SLA tier. | No |
| **Azure ML managed online endpoints** | **No — managed online endpoints do not scale to zero.** You pay 24/7. | n/a | Medium | No |
| Azure ML **batch endpoints** | Yes (backed by a compute cluster with `min_instances 0`) | 4–8 min node allocation | Medium. Heavyweight SDK, workspace, environments, a lot of ceremony for one job type. | Only if you want the ML lineage/registry features |
| **Azure Batch** (pool with autoscale to 0, low-priority/spot nodes) | Yes, autoscale formula to 0 | 4–8 min VM allocation + image pull | Medium. The service itself is **free** — you pay only for the VMs [DOC], so it is the cheapest managed path. But you write autoscale formulas and manage container configs. | **The right upgrade at scale** |
| **Plain GPU VM + worker loop** | Only if you write the start/stop logic (Functions timer + `az vm start/deallocate`) | 60–120 s VM boot from deallocated, plus image pull | Medium-low to build, medium to keep alive. Deallocated VMs still bill for the OS disk. | Fine as a hack; don't build the product on it |

**Choose Azure Container Apps Jobs.** For a solo developer the operational-burden column dominates
everything else, and ACA Jobs is the only Azure option where "run a container on a GPU when a queue
message arrives, and pay nothing when the queue is empty" is a single resource declaration.

Concretely:

```bash
RG=ledge-rg
LOC=westus3
ENV=ledge-env
ACR=ledgeacr
SA=ledgestorage

az group create -n $RG -l $LOC

az storage account create -n $SA -g $RG -l $LOC \
  --sku Standard_LRS --kind StorageV2 --access-tier Hot \
  --min-tls-version TLS1_2 --allow-blob-public-access false

az storage container create --account-name $SA -n uploads --auth-mode login
az storage container create --account-name $SA -n results --auth-mode login
az storage container create --account-name $SA -n weights --auth-mode login
az storage queue  create --account-name $SA -n jobs     --auth-mode login

az acr create -n $ACR -g $RG --sku Basic

# Workload-profiles environment (NOT a Consumption-only environment —
# serverless GPU is unsupported there)
az containerapp env create -n $ENV -g $RG -l $LOC --enable-workload-profiles

# Add the serverless GPU profile. This is the step that fails if you lack quota.
az containerapp env workload-profile add \
  -n $ENV -g $RG \
  --workload-profile-name gpu-a100 \
  --workload-profile-type Consumption-GPU-NC24-A100

# Check what the environment thinks you're allowed
az containerapp env list-usages -n $ENV -g $RG -o table

# The worker: event-driven job, one execution per queue message
az containerapp job create \
  -n reconstruct -g $RG --environment $ENV \
  --workload-profile-name gpu-a100 \
  --trigger-type Event \
  --replica-timeout 3600 \
  --replica-retry-limit 1 \
  --parallelism 1 --replica-completion-count 1 \
  --min-executions 0 --max-executions 4 \
  --polling-interval 20 \
  --scale-rule-name jobqueue \
  --scale-rule-type azure-queue \
  --scale-rule-metadata "accountName=$SA" "queueName=jobs" "queueLength=1" \
  --scale-rule-auth "connection=queue-conn" \
  --secrets "queue-conn=<CONNECTION_STRING>" \
  --image $ACR.azurecr.io/ledge-worker:1 \
  --cpu 24 --memory 220Gi \
  --registry-server $ACR.azurecr.io --registry-identity system
```

Notes on that command:
- `--replica-timeout 3600`. The default is 1800 s. Set it explicitly and generously. I found **no
  documented hard ceiling** on `replicaTimeout` [DOC — absence of evidence]; confirm empirically
  before relying on jobs longer than an hour.
- `--max-executions 4` caps concurrent GPUs, which caps your worst-case hourly burn at 4 × $6.35.
  **Set this deliberately.** It is your circuit breaker against a bug that enqueues 10,000 messages.
- `--min-executions 0` is what gives you scale-to-zero.
- Use **managed identity for ACR** (`--registry-identity system`) rather than an admin password.
- KEDA needs the queue connection. A connection string in a secret is the documented path; you can
  move to workload identity later.

### 6.4 When to leave Container Apps

The moment your GPU-hours per month exceed roughly **80**, self-managed spot becomes worth the
engineering. ACA all-in is $6.354/GPU-hr; spot `NC24ads_A100_v4` is $0.679/GPU-hr, and even
assuming 40% waste on idle nodes and evictions, effective cost is ~$0.95/GPU-hr. You save $5.40
per GPU-hour.

At 16.5 min/room that is **~290 rooms/month**. Below that, the savings are under $150/month and not
worth your week. Above **1,000 rooms/month** ($1,500+/month of savings) it is clearly worth moving
to **Azure Batch** with a low-priority `NC24ads_A100_v4` or `NC24lds_xl_RTXPRO6000BSE_v6` pool
autoscaling to zero.

### 6.5 Results and CDN

**Blob Storage** in the same account, container `results`. Serve via a read-only user-delegation SAS.

**Do not add a CDN yet.** Your first 100 GB/month of egress is free [PRICED], and at 20 MB/room that
covers 5,000 room downloads. **Azure Front Door Standard** is ~$35/month base plus per-GB — you
would be paying $35/month to save $0. Add it when (a) egress exceeds ~500 GB/month, or (b) you have
international users complaining about download latency.

When you do add it: **Azure Front Door Standard** with the storage account as origin. Skip the
classic "Azure CDN" products, which are on a deprecation path.

### 6.6 Notification

**Send APNs directly from the worker.** APNs HTTP/2 with a `.p8` token key is about 50 lines with
any JWT library, costs nothing, has no per-message quota, and removes a service from your diagram.
Store the `.p8` in **Azure Key Vault** and read it with the job's managed identity.

**Azure Notification Hubs** is the "proper" Azure answer and its **Free tier is genuinely free**
(500 active devices, 1M pushes/month); Basic is **$10/month** for 200k devices and 10M pushes
[PRICED]. Its value is cross-platform fan-out and tag-based targeting, neither of which you need for
"tell device X its job is done."

**Design the UX so push is an optimisation, not a dependency.** Push delivery is best-effort. The
phone should:
1. Poll `GET /jobs/{id}` every few seconds while the app is in the foreground.
2. Receive a **background push** (`content-available: 1`) if it gets backgrounded.
3. Optionally drive an **ActivityKit Live Activity** with push updates so the lock screen shows a
   real progress bar over the 2–15 minutes. This turns your worst UX liability (the wait) into a
   feature.

### 6.7 Auth: how the phone authenticates with no shipped secret

This is the part people get wrong, so here it is precisely.

**Layer 1 — prove the client is your app, not a script.** Apple **App Attest** (`DCAppAttestService`).
On first launch the app generates a hardware-backed key in the Secure Enclave and gets an attestation
from Apple; your API verifies it against Apple's root and stores the public key against a device
record. Every subsequent request carries an *assertion* signed by that key over the request body,
which your API verifies. **Nothing secret ships in the binary** — the private key is generated on
device and never leaves the Secure Enclave.

If you also want user accounts, layer **Sign in with Apple** → **Microsoft Entra External ID**
(the CIAM product, formerly Azure AD B2C) on top and validate the JWT in the API. App Attest and
Sign in with Apple are complementary: one attests the *app*, the other identifies the *user*.

**Layer 2 — the API holds no storage key either.** Give the API container app a **system-assigned
managed identity** and grant it `Storage Blob Data Contributor` on the storage account. The API then
mints a **user-delegation SAS** — a SAS signed with a key obtained from Entra ID via the managed
identity, *not* with the storage account key:

```
POST /jobs  →  api calls getUserDelegationKey(), returns a SAS with:
                 permissions   = "cw"      (create + write only, no read, no delete)
                 resource      = one blob: uploads/{jobId}/capture.mp4
                 expiry        = now + 15 min
                 protocol      = https only
```

Then **run `az storage account update --allow-shared-key-access false`**. This disables the account
keys entirely. Now there is no long-lived credential anywhere in the system that could leak: not in
the app, not in the API's config, not in an environment variable.

**Layer 3 — rate limit.** App Attest stops casual abuse but not a determined attacker with a
jailbroken phone. Because each job costs you ~$1.75 of real GPU money, put a hard per-device quota in
the API (e.g. 5 jobs/day, 20/month) and enforce `--max-executions` on the job as the backstop.

---

## 7. Cost model

### 7.1 Per room

**Assumption**: 15 min of pipeline + 1.5 min of cold start = **990 billed seconds** on
`Consumption-GPU-NC24-A100`. [EST — this is the number to measure first.]

| Component | Quantity | Rate [PRICED] | Cost |
|---|---|---|---|
| GPU-seconds | 990 | $0.000529 | **$0.524** |
| vCPU-seconds | 990 × 24 = 23,760 | $0.000024 | **$0.570** |
| GiB-seconds | 990 × 220 = 217,800 | $0.000003 | **$0.653** |
| Blob write ops (chunked upload, ~50 ops) | 50 | $0.05 / 10k | $0.0003 |
| Blob read ops (worker reads, phone downloads) | ~100 | $0.004 / 10k | $0.00004 |
| Storage, first month (150 MB video ×7 days + 20 MB result) | ~0.05 GB-mo | $0.0184/GB-mo | $0.001 |
| Egress (20 MB result, ~2 downloads) | 0.04 GB | $0 under 100 GB free tier | $0.000 |
| Queue ops | ~10 | $0.05 / 10k | $0.00005 |
| **Total** | | | **≈ $1.75** |

**Sensitivity.** Because the cost is almost purely GPU-time, it scales linearly with pipeline
duration:

| Pipeline wall clock | Billed s | $/room |
|---|---|---|
| 8 min | 570 | $1.01 |
| 12 min | 810 | $1.43 |
| **15 min** | **990** | **$1.75** |
| 25 min | 1,590 | $2.81 |
| 40 min | 2,490 | $4.39 |

**And on the assumption I flagged in §0**: if the consumption-GPU replica is billed for the
*requested* CPU/memory rather than the full profile slab, and you request 4 vCPU / 16 GiB, the
all-in rate falls from $6.354/hr to **$2.42/hr** and the per-room cost drops from **$1.75 to $0.67**.
Measure it — it is a 2.6× swing on the largest line in your bill.

### 7.2 Monthly, all in

Fixed costs, on the recommended architecture:

| Item | $/month |
|---|---|
| Azure Container Registry, Basic (10 GiB included) [PRICED] | $5.00 |
| Container Apps environment | $0 — **no management fee unless you add a Dedicated profile** [DOC] |
| Storage account | $0 fixed; usage only |
| Storage Queue | $0 fixed |
| Notification Hubs Free tier [PRICED] | $0 |
| Key Vault (standard, few operations) | ~$0.10 |
| Log Analytics workspace (ACA logs) | $3–$200 depending on volume — **see the warning below** |
| API app on Consumption, `minReplicas: 0` | Absorbed by the free grant at low volume |

**Log Analytics is the classic Azure bill surprise.** Container Apps sends stdout/stderr there by
default at roughly **$2.30/GB ingested**. A chatty PyTorch training loop writing a line per iteration
across 15k iterations × 1,000 rooms will quietly cost you more than the GPUs. **Set the environment's
log destination to `azure-monitor` with a Basic-tier table, or to `none` plus your own structured
logging to Blob, and turn training-loop verbosity down.** Budget conservatively.

Applying the free grant (180,000 vCPU-s and 360,000 GiB-s per month, subscription-wide):

| | 10 rooms | 100 rooms | 1,000 rooms | 10,000 rooms |
|---|---|---|---|---|
| Billed GPU-seconds | 9,900 | 99,000 | 990,000 | 9,900,000 |
| GPU meter | $5.24 | $52.37 | $523.71 | $5,237.10 |
| vCPU meter (after free grant) | $1.38 | $52.70 | $565.92 | $5,698.08 |
| Memory meter (after free grant) | $5.45 | $64.26 | $652.32 | $6,532.92 |
| **Compute subtotal** | **$12.07** | **$169.33** | **$1,741.95** | **$17,468.10** |
| Blob storage (7-day video retention + results kept) | $0.05 | $0.35 | $3.20 | $32.00 |
| Blob + queue operations | $0.01 | $0.10 | $1.00 | $10.00 |
| Egress (20 MB × 2 downloads/room; 100 GB free) | $0 | $0 | $0 | $26.10 |
| Container Registry | $5.00 | $5.00 | $5.00 | $50.00 (Premium) |
| Logs (assumed disciplined) | $3.00 | $10.00 | $50.00 | $200.00 |
| API + Key Vault + misc | $0.10 | $2.00 | $10.00 | $30.00 |
| **TOTAL** | **≈ $20** | **≈ $187** | **≈ $1,811** | **≈ $17,816** |
| **Per room** | $2.02 | $1.87 | $1.81 | $1.78 |

**Read the 10,000-room column as a signal, not a plan.** 10,000 rooms/month is 2,750 GPU-hours,
i.e. **3.8 A100s running 24/7**. At that duty cycle you are paying serverless prices for what is
functionally a dedicated fleet. Move to Azure Batch on spot `NC24ads_A100_v4` ($0.679/hr) or
`NC24lds_xl_RTXPRO6000BSE_v6` ($0.209/hr) and the compute line goes from $17,468 to roughly
$2,500–$3,500 including eviction waste. **A ~5× saving that justifies real engineering.**

### 7.3 Things people forget, itemised

- **Egress is free to 100 GB/month, then $0.087/GB** [PRICED], falling to $0.07 above 51 TB. Your
  20 MB result payloads make this a non-issue for a long time. It would *not* be a non-issue if you
  shipped uncompressed PLY splats at 300 MB each — **SOG compression is a cost decision as well as a
  UX decision.**
- **Inter-region transfer is $0.02/GB** [PRICED]. Keep storage, Container Apps, and ACR in the *same
  region*. A cross-region ACR pull on every cold start would cost more than the GPU.
- **Cross-AZ transfer is $0.01/GB each way** [PRICED]. Use LRS, not ZRS, unless you have a
  durability requirement.
- **Deallocated VMs still bill for their OS disk.** Irrelevant on the ACA path; relevant if you
  fall back to a VM.
- **Log Analytics.** See above. The most common way to be surprised by an Azure bill.
- **Retention.** 10,000 rooms × 170 MB is 1.7 TB/month *accumulating*. The lifecycle rule that
  deletes source video after 7 days is worth $30/month at that scale and $360/year of compounding
  storage you never look at.

---

## 8. Alternatives, fairly assessed

You asked for the Azure answer and it is above. Here is the honest comparison, because you should
know what you are choosing against. All prices below are **[DOC]** — read off each vendor's public
pricing page on 2026-08-02 — not [PRICED] via an API.

### 8.1 Effective cost per room

Normalising to my 15-minute A100-equivalent pipeline, adjusted for relative GPU speed [EST]:

| Provider | Best-fit hardware | $/hr all-in | Est. min/room | **$/room** | Setup effort |
|---|---|---|---|---|---|
| **Modal** | A100-40GB | ~$2.73 (GPU + 8 core + 32 GiB) | 16 | **$0.73** | **Hours.** Python decorators; no Docker, no YAML |
| **Modal** | L40S | ~$2.59 | 18 | **$0.78** | Hours |
| **RunPod Serverless** | L40S flex | $1.75 | 20 | **$0.58** | Half a day |
| **RunPod Serverless** | A100 flex | $2.72 | 16 | **$0.73** | Half a day |
| **GCP Cloud Run (GPU)** | L4, 4 vCPU / 16 GiB | ~$1.16 | 30 | **$0.58** | **Half a day.** Closest architectural twin to ACA |
| **Azure ACA (recommended)** | A100 | $6.354 | 16.5 | **$1.75** | 2–5 days |
| **Replicate** | A100-80GB | $5.04 | 16 | **$1.34** + idle charges | Hours, but you fit their model-serving shape |
| **AWS Batch** | g6e.xlarge spot (L40S) | $1.38 | 20 | **$0.46** | **Days.** Batch + ECR + IAM + queues |
| **Lambda Labs** | on-demand box only | $1.99–$3.29 | n/a | **Bad fit** | You rent a whole machine by the hour; no per-job billing, no spot |
| **Fly.io** | — | — | — | **Dead** | **GPUs are deprecated and unavailable after August 1** [DOC] |

### 8.2 The honest summary

**Modal is the right answer for a solo developer who has not already committed to Azure.** You write
a Python function, decorate it with `@app.function(gpu="A100")`, and it runs on a GPU that starts in
seconds and bills per second to zero. There is no queue to provision, no registry, no environment,
no quota ticket, no workload profile. It is roughly **2.4× cheaper per room** than the Azure design
above and about a fifth of the setup work. The Starter plan includes $30/month of credit, which
covers your first ~40 rooms free.

**RunPod is the cheapest of the managed options** and its serverless L40S at $1.75/hr is well matched
to a 24 GB workload. It is a smaller company with a rougher control plane; treat that as the
trade-off you are making for the price.

**GCP Cloud Run with GPU deserves a specific call-out.** It is architecturally *the same design* as
the Azure recommendation — a serverless container, scale to zero, queue-triggered, Cloud Run Jobs
included — but the GPU on offer is an **L4 with 24 GB**, which is the card this workload actually
wants, at roughly **$1.16/hr all-in versus Azure's $6.35**. Google also publishes a measured
**~5-second instance start with drivers pre-installed** [DOC], which is an order of magnitude better
than anything Azure claims. If the choice of cloud were still open, this is the one I would pick.

**AWS has no true serverless GPU.** Fargate does not do GPUs. SageMaker managed online endpoints do
not scale to zero; SageMaker *async* inference does but with multi-minute cold starts and a heavy
SDK. The real AWS answer is Batch on spot `g6e` — cheap per room, but strictly more operational work
than ACA for a solo developer, with IAM as the tax.

**Replicate is a model-hosting platform, not a batch-job platform.** It bills for setup time and
idle time on private models, which is exactly wrong for a bursty 15-minute job. Skip.

**Lambda Labs has no spot and no per-job billing.** You rent a machine and pay while it sits idle.
For steady 24/7 training it is excellent value; for bursty per-room jobs it is the worst option on
this list.

**Fly.io is out.** Their docs state GPUs are deprecated and unavailable after August 1.

### 8.3 So why would you still choose Azure?

Legitimate reasons, and they may well apply:

- **You already have Azure credits, an MSDN/startup allocation, or a Microsoft partnership.** Credits
  make Azure's list-price disadvantage vanish. If you have $25k of Azure credit, the correct answer
  is Azure and this analysis is moot.
- **Enterprise or institutional customers** who require the data to stay in a named tenant, region,
  or compliance boundary. Modal and RunPod will not satisfy a procurement questionnaire from a
  county emergency-management office; Azure will.
- **You want one bill, one identity system, one support contract.**
- **You expect to sell to organisations that are already on Azure.**

If none of those apply, run the first version on Modal, learn what the pipeline actually costs and
how long it actually takes, and port to Azure later with real numbers in hand. The port is a day's
work; the knowledge is worth weeks.

---

## 9. Container images and model weights

### 9.1 Base image

The Container Apps GPU platform currently provides **NVIDIA driver 570 with CUDA runtime 12.x**,
transitioning to **driver 580 / CUDA 13.x** starting no earlier than 2026-05-23 and rolling out
region by region [DOC]. Microsoft's explicit guidance: if you ship your own CUDA runtime in the
image, you are insulated from the transition and no image changes are required [DOC].

**So ship your own CUDA runtime and pin it.**

```dockerfile
# ---------- build stage ----------
FROM nvidia/cuda:12.8.1-cudnn-devel-ubuntu22.04 AS build
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      python3.11 python3.11-dev python3-pip git build-essential ninja-build \
 && rm -rf /var/lib/apt/lists/*

# Compile CUDA kernels for the EXACT target arch at build time.
#   A100 = 8.0   T4 = 7.5   L4/L40S = 8.9   RTX PRO 6000 (Blackwell) = 12.0
# Listing only what you deploy on keeps the image small and avoids runtime JIT.
ENV TORCH_CUDA_ARCH_LIST="8.0"
ENV MAX_JOBS=8
RUN pip install --no-cache-dir torch==2.8.* --index-url https://download.pytorch.org/whl/cu128
RUN pip wheel --no-cache-dir --wheel-dir /wheels gsplat nerfview <your other deps>

# ---------- runtime stage ----------
FROM nvidia/cuda:12.8.1-cudnn-runtime-ubuntu22.04
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update && apt-get install -y --no-install-recommends \
      python3.11 python3-pip ffmpeg ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /wheels /wheels
RUN pip install --no-cache-dir torch==2.8.* --index-url https://download.pytorch.org/whl/cu128 \
 && pip install --no-cache-dir /wheels/*.whl && rm -rf /wheels

# Every cache the ML stack might try to write to the internet at runtime,
# redirected to the ephemeral volume we populate at startup.
ENV TORCH_HOME=/weights \
    HF_HOME=/weights/hf \
    HF_HUB_OFFLINE=1 \
    TRANSFORMERS_OFFLINE=1 \
    XDG_CACHE_HOME=/weights/cache \
    PYTHONUNBUFFERED=1

COPY app/ /app/
WORKDIR /app
ENTRYPOINT ["/app/entrypoint.sh"]
```

**Why this shape:**
- **`-runtime` not `-devel` at the end.** The devel image is 7–9 GB; runtime is ~2 GB. Multi-stage
  gets you compiled kernels without shipping nvcc. Target **under 4 GB total**.
- **`TORCH_CUDA_ARCH_LIST` set to exactly one arch.** gsplat and similar libraries JIT-compile CUDA
  kernels on first use if a matching prebuilt is absent. That JIT is **90–300 seconds** and it
  happens on *every cold start* because the container filesystem is ephemeral. Compiling at build
  time is the single largest cold-start win available to you. If you might run on both A100 and T4,
  use `"7.5;8.0"` and accept a slightly larger image — still far better than JIT.
- **`HF_HUB_OFFLINE=1`.** Prevents a silent 30-second stall (or a hard failure) when
  `transformers`/`huggingface_hub` phones home from inside a container with restricted egress.
- **No `pip install` at runtime.** Ever.

### 9.2 Keeping weights out of the image

Model weights (SAM 2/3 ≈ 0.2–2.4 GB, VGGT-1B ≈ 5 GB, a depth model ≈ 0.1–1.5 GB) would push the
image past 10 GB and make every cold start miserable. Two options:

**Option A — download from Blob at startup (recommended).**

```bash
#!/usr/bin/env bash
# entrypoint.sh
set -euo pipefail
mkdir -p /weights
if [ ! -f /weights/.complete ]; then
  # In-region blob → container is very fast; a few GB in seconds, not minutes.
  azcopy copy \
    "https://${SA}.blob.core.windows.net/weights/*" /weights/ \
    --recursive --check-md5 FailIfDifferent
  touch /weights/.complete
fi
exec python3 -u worker.py
```

Authenticate `azcopy` with the job's **managed identity** (`azcopy login --identity`) so no key is
involved. In-region blob-to-container throughput is high enough that 5 GB lands in well under a
minute; verify with your own timing.

This is my recommendation because it is simple, has no mount semantics to debug, and gives you a
clean way to version weights (`weights/v3/...`) without rebuilding the image.

**Option B — Azure Files storage mount.** Microsoft's documented advice for large files [DOC]. Be
aware of a reported limitation: **NFS Azure Files volume mounts do not work on GPU consumption
workload profiles** [DOC — a Microsoft Q&A thread, not the reference docs]. SMB mounts are the
supported path. Mounts add a persistent cache across cold starts, which is their advantage over
Option A; they also add a failure mode.

### 9.3 Cold start, measured and mitigated

**I have no measured number for Container Apps serverless GPU cold start.** Microsoft says
"optimized cold start" and publishes no figure [DOC]. My estimate is **60–180 seconds** for a 4 GB
image with weights on Blob, assuming no CUDA JIT [EST]. Community reports for non-GPU ACA cold
starts are ~5 s; GPU adds image size, driver/CUDA context init, and weight loading.

Budget for it, measure it on day one, and mitigate in this order:

1. **Precompile CUDA kernels at build time** (§9.1). Biggest single win. Can be minutes.
2. **Keep the image under 4 GB** and in an **ACR in the same region**.
3. **Weights on Blob or a mount**, never in the image [DOC].
4. **ACR artifact streaming**, which lets the container start before the whole image has been pulled
   [DOC]. **Requires ACR Premium — $50/month vs $5 for Basic** [PRICED]. Do this only after you have
   *measured* that image pull is your bottleneck. For a 4 GB image it may not be.
5. **Prewarm on a schedule** if usage is predictable. Microsoft's own suggestion is a job that wakes
   the app before the working day [DOC]. For a consumer app with unpredictable traffic this mostly
   burns money.
6. **Do not set `minReplicas: 1` on a GPU app.** That is $4,600/month to avoid a 2-minute wait, and
   at $6.354/hr it is the most expensive mistake available in this architecture.

**And design the product so cold start does not matter.** Your job takes 15 minutes. A 2-minute cold
start is 13% of a wait the user already knows about. A Live Activity showing "Reconstructing your
room — about 12 minutes left" makes the whole thing feel intentional. This is a UX problem with a
UX solution, and it is much cheaper than the infrastructure solution.

---

## 10. What to do first, in order

1. **Create a real pay-as-you-go subscription** with a card on it. Not a trial, not sponsorship, not
   MSDN. This is the highest-leverage decision for quota approval and it takes five minutes.
2. **Test the quota claim.** `az containerapp env create --enable-workload-profiles` then
   `az containerapp env workload-profile add --workload-profile-type Consumption-GPU-NC24-A100`.
   If it succeeds, you have skipped the entire quota problem. If it fails, file the manual quota
   request now — it may take days, and everything else can proceed in parallel.
3. **Run a 30-line `nvidia-smi` job** on a GPU workload profile. This proves ACA *Jobs* + serverless
   GPU works together, which is my largest unverified assumption. **Time the cold start.**
4. **Run your real 3DGS training once, by hand, on any GPU you can get.** Record wall clock and peak
   VRAM. This is the number that determines whether every cost figure in this document is right or
   4× wrong.
5. **Check your first bill in Cost Management**, filtered to the three Container Apps meters. Divide
   by seconds run. This settles the vCPU/memory billing question in §3.3 and either halves or
   confirms your per-room cost.
6. **Set `--max-executions`** to a number whose worst-case hourly burn you are willing to pay, before
   you point anything real at the queue.
7. **Set the log destination and a budget alert** before you have users.

---

## 11. Open questions I could not settle from the desk

Listed so nobody spends a day rediscovering that these are open.

1. **Is a consumption-GPU replica billed for the full 24 vCPU / 220 GiB slab, or for the requested
   `cpu`/`memory`?** Two sources say the slab; it is a 3× swing on cost. Settle it with one bill.
2. **Does an ACA *Job* (not App) actually accept a `Consumption-GPU-*` workload profile in
   `westus3`?** Docs and a Microsoft blog both imply yes; neither shows a working job YAML with a
   GPU profile.
3. **Is there a hard maximum on `replicaTimeout`?** I found none documented. If it caps below your
   pipeline duration, the whole design changes shape (you would checkpoint and re-enqueue).
4. **Real cold-start seconds** for a 4 GB CUDA image on the A100 profile with weights pulled from
   in-region Blob.
5. **Regional availability and quota for `NCadsxl RTX PRO 6000 BSE v6`.** If it is generally
   available in West US 3 with obtainable spot quota, the whole self-managed cost picture improves by
   another 3×, and it becomes the obvious Batch pool SKU.
6. **Whether serverless GPU quota is genuinely on by default for pay-as-you-go**, given that the
   same documentation page says both that it is and that a support case is required.
7. **Actual peak VRAM** for your specific 3DGS configuration on a room-scale capture. If it is under
   14 GB, the T4 becomes viable and a whole cheaper tier opens up; if it is over 24 GB, the L4-class
   alternatives in §8 stop working and the A100 recommendation becomes genuinely necessary rather
   than incidental.

---

## Sources

Prices marked [PRICED] were retrieved from the Azure Retail Prices API on 2026-08-02:
`https://prices.azure.com/api/retail/prices` — services `Virtual Machines`, `Azure Container Apps`,
`Storage`, `Bandwidth`, `Container Registry`, `Notification Hubs`, `Service Bus`, in `eastus`,
`westus3`, `westus`.

Documentation and vendor pages read on 2026-08-02:

- [Using serverless GPUs in Azure Container Apps](https://learn.microsoft.com/en-us/azure/container-apps/gpu-serverless-overview)
- [Comparing GPU types in Azure Container Apps](https://learn.microsoft.com/en-us/azure/container-apps/gpu-types)
- [Workload profiles in Azure Container Apps](https://learn.microsoft.com/en-us/azure/container-apps/workload-profiles-overview)
- [Jobs in Azure Container Apps](https://learn.microsoft.com/en-us/azure/container-apps/jobs)
- [Quotas for Azure Container Apps](https://learn.microsoft.com/en-us/azure/container-apps/quotas)
- [Reducing cold-start time on Azure Container Apps](https://learn.microsoft.com/en-us/azure/container-apps/cold-start)
- [Azure Container Apps pricing](https://azure.microsoft.com/en-us/pricing/details/container-apps/)
- [Announcing GA for Azure Container Apps Serverless GPUs](https://techcommunity.microsoft.com/blog/appsonazureblog/announcing-ga-for-azure-container-apps-serverless-gpus/4394302)
- [NC RTX PRO 6000 Blackwell Server Edition v6 sizes series](https://learn.microsoft.com/en-us/azure/virtual-machines/sizes/gpu-accelerated/nc-rtxpro6000-bse-v6-series)
- [Azure NCv6 Public Preview](https://techcommunity.microsoft.com/blog/azurehighperformancecomputingblog/azure-ncv6-public-preview-the-new-unified-platform-for-converged-ai-and-visual-c/4472704)
- [Azure container app — Consumption profile + GPU cost calculation (MS Q&A)](https://learn.microsoft.com/en-us/answers/questions/5823616/azure-container-app-consuption-profile-gpu-cost-ca)
- [Repeated GPU quota rejection for sponsorship subscription (MS Q&A)](https://learn.microsoft.com/en-au/answers/questions/5793131/repeated-gpu-quota-rejection-for-azure-sponsorship)
- [Modal pricing](https://modal.com/pricing)
- [RunPod pricing](https://www.runpod.io/pricing)
- [Replicate pricing](https://replicate.com/pricing)
- [Fly GPUs — deprecated](https://fly.io/docs/gpus/)
- [Configure GPUs for Cloud Run jobs](https://docs.cloud.google.com/run/docs/configuring/jobs/gpu)
- [GPU support for Cloud Run services](https://docs.cloud.google.com/run/docs/configuring/services/gpu)
- [gsplat: An Open-Source Library for Gaussian Splatting (arXiv:2409.06765)](https://arxiv.org/pdf/2409.06765) — source of the 19.39 min / 30k iter / A100 anchor
- [PlayCanvas: SOG format for Gaussian splatting](https://blog.playcanvas.com/playcanvas-open-sources-sog-format-for-gaussian-splatting/) — source of the ~10.5 bytes/Gaussian compression figure

Internal documents referenced: `docs/research/camera-scan-arkit.md` (ARKit VIO poses are metric on
non-LiDAR iPhones — the fact that lets the phone ship poses and lets the server skip SfM),
`docs/research/camera-scan-guidance.md` (60–90 s capture, ≥40 keyframes — the basis for the upload
size estimate), `docs/research/camera-scan-paper.md` (GaussianProperty's ~5 min/object 3DGS on an
RTX A6000 — a sanity check on the training-time estimate).
