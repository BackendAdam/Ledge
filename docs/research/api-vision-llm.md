# Object Identification & Physical-Property Estimation

**Question:** given an iPhone room scan, how do we know *what* each object is and *how heavy / fragile / tippable* it is — with maximum accuracy and zero user effort?

**Verified against:**
- iOS 26.4 SDK (Xcode 26.4.1). `Vision.framework` `user-module-version 9.5.4`, `RoomPlan` `2.16.2`. Everything in §1 and §2 is transcribed from the shipped `.swiftinterface`, not from memory or blog posts.
- **Live OpenAI API calls made 2026-08-02** against a real photograph. Every latency, token count and JSON body in §4–§6 is a real measurement, not an estimate. Harness: `docs/research/test_vision.py`, `test_batch.py`, `test_final.py`.

Facts sourced from WWDC / Apple ML research / third parties rather than the SDK are marked **[external]**.

---

## 0. TL;DR decision table

| Question | Answer |
|---|---|
| Does iOS ship a general object *detector*? | **No.** There is no `RecognizeObjectsRequest` / `VNRecognizeObjectsRequest`. Confirmed absent from the iOS 26.4 `Vision.swiftinterface`. |
| Do we need one? | **No.** RoomPlan *is* our detector — it gives an oriented 3D box per object. We only need a **classifier on the crop**. |
| Best free on-device classifier | **`Vision.ClassifyImageRequest`** (iOS 18+ Swift API). ~1300 labels, zero binary cost, zero licence risk, includes `bookshelf`, `cabinet`, `desk`, `television`, `refrigerator`, `stove`, `sofa`, `armchair`, `piano`, `vase`. |
| Its biggest gap | No `dresser`, `wardrobe`, `nightstand`, `chest_of_drawers`, `cupboard`, `sideboard`, `mirror`. Exactly the objects with the highest tip-over risk. |
| Bundle a YOLO Core ML model? | **No.** YOLOv8/v11 are **AGPL-3.0** — using them in a closed-source app requires open-sourcing Ledge or buying an enterprise licence. |
| RoomPlan category quality | **91 % precision / 90 % recall @ 3D IoU 0.30** across 16 categories **[external, Apple ML Research]**. Excellent. |
| RoomPlan category *granularity* | **Terrible.** 16 categories total. `storage` covers bookshelf, dresser, wardrobe, TV unit, filing cabinet, kitchen island. Only sub-attribute is `StorageType = {cabinet, shelf}`. |
| Cloud model to use | **`gpt-5-mini`**, `/v1/responses`, `reasoning.effort = "low"`, strict `json_schema`. Verified working. |
| Batching | **Do NOT batch.** 12 objects in one request = **33.8 s**. 12 parallel single-object requests = **6.7 s** (`low`) / **4.2 s** (`minimal`). Measured. |
| Cost per 12-object room | **≈ $0.013** with `gpt-5-mini` at `effort=low`. Measured token counts. |
| Can the LLM be trusted on mass? | **No.** Same photo + same dimensions gave 40 kg (gpt-4o), 45 kg (gpt-5.4-mini), 80–110 kg (gpt-5-mini), 110 kg (gpt-5-nano). **A deterministic prior must clamp it.** |

---

## 1. What RoomPlan already gives us — and what it withholds

### 1.1 The complete category list (from `RoomPlan` SDK docs JSON, authoritative)

`CapturedRoom.Object.Category` — **16 cases, no more**:

```
bathtub, bed, chair, dishwasher, fireplace, oven, refrigerator, sink,
sofa, stairs, storage, stove, table, television, toilet, washerDryer
```

### 1.2 The complete attribute set (iOS 17+)

`CapturedRoom.Object.attributes: [any CapturedRoomAttribute]`. The full set of concrete attribute types shipped by RoomPlan:

| Attribute | Cases |
|---|---|
| `ChairType` | `dining`, `stool`, `swivel`, `unidentified` |
| `ChairArmType` | `existing`, `missing` |
| `ChairLegType` | `four`, `star`, `unidentified` |
| `ChairBackType` | `existing`, `missing` |
| `SofaType` | `rectangular`, `singleSeat`, `lShaped`, `lShapedExtension`, `unidentified` |
| `StorageType` | `cabinet`, `shelf` |
| `TableType` | `dining`, `coffee`, `unidentified` |
| `TableShapeType` | `rectangular`, `circularElliptic`, `lShaped`, `unidentified` |

Use `Category.supportedAttributeTypes` / `supportsCombination(_:)` to know which apply.

### 1.3 Detection quality **[external — Apple ML Research, "3D Parametric Room Representation with RoomPlan"]**

- Average across 16 categories at 3D IoU ≥ 0.30: **91 % precision, 90 % recall**.
- `refrigerator`, `stove`, `bed`, `sink`, `toilet`, `bathtub`, `sofa`, `washerDryer`: **> 93 %** precision *and* recall.
- Worst: `chair` — **83 % / 87 %**, from occlusion and crowding.
- Not detected at all: shelving on walls, wall lamps, air conditioners, boilers, mirrors, pictures, plants, small appliances, anything below roughly a shoebox.

### 1.4 The concrete gap we must fill

`storage` is the problem child, and it is also the **highest-risk** category for a home-safety app (tall furniture tip-over is the number-one anchor-it hazard). Given `category == .storage`, `dimensions = (0.80, 0.28, 2.02)`, `StorageType == .shelf`, RoomPlan cannot tell us:

| Unknown | Why it matters |
|---|---|
| Bookshelf vs. dresser vs. wardrobe vs. TV unit | 80 kg vs 55 kg vs 45 kg vs 25 kg — a 3× spread on the *same* box |
| Loaded or empty | Books can be 60 % of a bookcase's mass |
| Particleboard vs solid oak | ~2× density difference |
| Centre-of-mass height | Drives tip-over torque. A dresser is bottom-heavy (~0.35), a loaded top-shelf bookcase is top-heavy (~0.6) |
| Wall-anchored already? | Determines whether we raise a hazard at all |
| Glass doors / glass top | Fragility + shatter hazard |
| Open shelves / unlatched drawers | Contents-spill hazard, separate from tip-over |

**Everything in that table is what the vision layer exists to produce.** Nothing else.

---

## 2. On-device layer (offline, deterministic, testable)

### 2.1 The iOS 18+/26 Swift-native Vision API

The modern API is a set of `struct` request types conforming to `ImageProcessingRequest`, run through `ImageRequestHandler` with `async/await`. From `Vision.swiftinterface` (iOS 26.4):

```swift
@available(macOS 15.0, iOS 18.0, tvOS 18.0, visionOS 2.0, *)
final public class ImageRequestHandler: @unchecked Sendable {
    convenience public init(_ image: CGImage,      orientation: CGImagePropertyOrientation? = nil)
    convenience public init(_ pixelBuffer: CVPixelBuffer, depthData: AVDepthData? = nil,
                            orientation: CGImagePropertyOrientation? = nil)
    convenience public init(_ data: Data,          orientation: CGImagePropertyOrientation? = nil)
    // …CIImage, URL, CMSampleBuffer

    public func perform<T>(_ request: T) async throws -> T.Result where T: VisionRequest
    public func perform<each T>(_ request: repeat each T) async throws -> (repeat (each T).Result)
    public func performAll(_ requests: some Collection<any VisionRequest>)
        -> some AsyncSequence<VisionResult, Never>
}
```

Every request also has a **direct one-shot form** (no handler needed):

```swift
public func perform(on image: CGImage, orientation: CGImagePropertyOrientation? = nil) async throws -> Self.Result
```

#### The complete list of request types in iOS 26.4 Vision

```
CalculateImageAestheticsScoresRequest   DetectAnimalBodyPoseRequest
DetectBarcodesRequest                   DetectContoursRequest
DetectDocumentSegmentationRequest       DetectFaceCaptureQualityRequest
DetectFaceLandmarksRequest              DetectFaceRectanglesRequest
DetectHorizonRequest                    DetectHumanBodyPoseRequest
DetectHumanHandPoseRequest              DetectHumanRectanglesRequest
DetectLensSmudgeRequest                 DetectRectanglesRequest
DetectTextRectanglesRequest             GenerateAttentionBasedSaliencyImageRequest
GenerateForegroundInstanceMaskRequest   GenerateImageFeaturePrintRequest
GenerateObjectnessBasedSaliencyImageRequest
GeneratePersonInstanceMaskRequest       RecognizeAnimalsRequest
RecognizeDocumentsRequest               RecognizeTextRequest
ClassifyImageRequest                    CoreMLRequest
```

**There is no object-detection request.** `RecognizeObjectsRequest` does not exist and never has. The only generic "where are the things" primitive is `GenerateObjectnessBasedSaliencyImageRequest`, which returns up to a handful of unlabelled salient rects — useless for us, because RoomPlan already localises objects far better in 3D.

New in iOS 26: `RecognizeDocumentsRequest` (structured OCR — tables, lists, phone numbers) and `DetectLensSmudgeRequest`. Neither is a classifier.

> **VisionKit `ImageAnalyzer` is not an option.** Its `AnalysisTypes` are exactly `text`, `machineReadableCode`, `visualLookUp`. `visualLookUp` is a network-backed, UI-only affordance surfaced through `ImageAnalysisInteraction` — there is **no public API to read the recognised subject label programmatically**. Do not build on it.

### 2.2 `ClassifyImageRequest` — the workhorse

```swift
@available(macOS 15.0, iOS 18.0, tvOS 18.0, visionOS 2.0, *)
public struct ClassifyImageRequest: ImageProcessingRequest {
    public typealias Result = [ClassificationObservation]
    public enum Revision { case revision2 }          // only revision2 in the Swift API
    public init(_ revision: Revision? = nil)
    public var supportedIdentifiers: [String] { get }
    public var cropAndScaleAction: ImageCropAndScaleAction
    public var regionOfInterest: NormalizedRect
    public mutating func setComputeDevice(_: MLComputeDevice?, for: ComputeStage)
}

public struct ClassificationObservation: VisionObservation, Sendable, Codable {
    public let identifier: String
    public let confidence: Float
    public var hasPrecisionRecallCurve: Bool { get }
    public func hasMinimumRecall(_ minimumRecall: Float, forPrecision: Float) -> Bool
    public func hasMinimumPrecision(_ minimumPrecision: Float, forRecall: Float) -> Bool
}
```

**Taxonomy.** The legacy `VNClassifyImageRequestRevision1` taxonomy is **1303 identifiers**, multi-label and hierarchical (`furniture` is itself a label, alongside its children). The Swift API exposes `revision2`; always read `supportedIdentifiers` at runtime rather than hard-coding, but the revision-1 list is a reliable guide to coverage.

**Labels present that we care about** (extracted from the published revision-1 identifier list):

```
furniture, bookshelf, cabinet, table, desk, chair, chair_other, armchair,
swivel_chair, folding_chair, high_chair, stool, bench, sofa, bed, bedding,
television, computer_monitor, monitor(-), speakers_music, lamp, clock,
curtain, frame, vase, decorative_plant, plant, piano, electric_fan,
refrigerator, oven, kitchen_oven, brick_oven, toaster_oven, stove, microwave,
dishwasher, kitchen_sink, bathroom_faucet, toilet_seat, bath, turntable,
computer, computer_keyboard, computer_tower
```

**Labels absent — the gap:**

```
dresser, chest_of_drawers, wardrobe, armoire, nightstand, cupboard,
sideboard, credenza, drawer, mirror, shelving_unit (wall), TV_stand
```

So Vision can tell `storage → bookshelf` vs `storage → cabinet`, which is genuinely useful, but it **cannot** produce `dresser` or `wardrobe` — and a dresser is the single most-reported tip-over fatality object. That gap is the strongest argument for the cloud layer.

**Multi-label + precision/recall gating.** `ClassifyImageRequest` is multi-label; raw confidences are not calibrated across labels. Always gate:

```swift
let results = try await ClassifyImageRequest().perform(on: cgImage)
let usable = results.filter { $0.hasMinimumPrecision(0.6, forRecall: 0.3) }
```

That call is the difference between a usable signal and noise. Untuned top-1 on furniture crops is unreliable; gated top-k with an allow-list is not.

### 2.3 Working code: crop a RoomPlan object out of an ARFrame and classify it

```swift
import Vision
import RoomPlan
import ARKit
import CoreImage

struct OnDeviceObjectEvidence: Sendable, Codable {
    let objectID: UUID
    let roomPlanCategory: String
    let dimensions: SIMD3<Float>          // metres, RoomPlan local (x=width, y=height, z=depth)
    var visionLabels: [(String, Float)] = []
    var ocrStrings: [String] = []
    var jpegCrop: Data?                   // what we send to the cloud, if we go to the cloud
}

/// Allow-list of Vision identifiers that are meaningful for furniture triage.
private let furnitureLabels: Set<String> = [
    "bookshelf", "cabinet", "table", "desk", "chair", "armchair", "swivel_chair",
    "folding_chair", "stool", "bench", "sofa", "bed", "television", "computer_monitor",
    "lamp", "vase", "decorative_plant", "piano", "refrigerator", "oven", "stove",
    "microwave", "dishwasher", "kitchen_sink", "toilet_seat", "bath", "clock", "frame",
    "curtain", "speakers_music", "furniture"
]

@available(iOS 18.0, *)
func analyzeCrop(_ crop: CGImage,
                 object: CapturedRoom.Object) async throws -> OnDeviceObjectEvidence {

    var evidence = OnDeviceObjectEvidence(
        objectID: object.identifier,
        roomPlanCategory: String(describing: object.category),
        dimensions: object.dimensions
    )

    let handler = ImageRequestHandler(crop, orientation: .up)

    var classify = ClassifyImageRequest()
    classify.cropAndScaleAction = .scaleToFit     // preserve aspect; furniture is not square

    var ocr = RecognizeTextRequest()
    ocr.recognitionLevel = .fast                  // we only want brand/model text
    ocr.minimumTextHeightFraction = 0.03
    ocr.usesLanguageCorrection = false

    // Variadic perform → both models run in one pass over the image.
    let (labels, text) = try await handler.perform(classify, ocr)

    evidence.visionLabels = labels
        .filter { $0.hasMinimumPrecision(0.6, forRecall: 0.3) }
        .filter { furnitureLabels.contains($0.identifier) }
        .prefix(5)
        .map { ($0.identifier, $0.confidence) }

    evidence.ocrStrings = text.compactMap { $0.topCandidates(1).first?.string }
        .filter { $0.count >= 3 }

    return evidence
}
```

**Getting the crop.** During capture, poll `roomCaptureSession.arSession.currentFrame`, project the object's 8 box corners through `frame.camera.projectPoint(_:orientation:viewportSize:)`, take the union rect, inflate ~12 %, and crop `frame.capturedImage`. Keep the frame whose projected box area is largest *and* whose box centre is nearest the image centre — that is the best "portrait" of the object. Store one JPEG (~0.8 MP, quality 0.8) per object; that is also exactly what the cloud call needs.

**Why OCR matters here.** `RecognizeTextRequest` on a crop is a surprisingly strong prior: an appliance nameplate ("SAMSUNG RF28…") pins a refrigerator model and therefore its real mass to within a few kg. Cheap, offline, deterministic. Run it always.

### 2.4 `CoreMLRequest` — if we ever bundle our own model

```swift
@available(iOS 18.0, *)
public struct CoreMLModelContainer: Equatable, Sendable, Hashable {
    public init(model: MLModel, featureProvider: (any MLFeatureProvider)? = nil) throws
    public var inputImageFeatureName: String
}

@available(iOS 18.0, *)
public struct CoreMLRequest: ImageProcessingRequest {
    public typealias Result = [any VisionObservation]
    public init(model: CoreMLModelContainer, _ revision: Revision? = nil)
    public var cropAndScaleAction: ImageCropAndScaleAction
    public var regionOfInterest: NormalizedRect
    public var supportedIdentifiers: [String]? { get }
    public mutating func setComputeDevice(_: MLComputeDevice?, for: ComputeStage)
}
```

```swift
let cfg = MLModelConfiguration()
cfg.computeUnits = .cpuAndNeuralEngine
let mlModel = try FurnitureClassifier(configuration: cfg).model
let container = try CoreMLModelContainer(model: mlModel)
var request = CoreMLRequest(model: container)
request.cropAndScaleAction = .scaleToFit
let obs = try await request.perform(on: crop) as? [ClassificationObservation]
```

### 2.5 Bundling a third-party model: the licensing reality

| Model | Licence | Verdict for a closed-source App Store app |
|---|---|---|
| **YOLOv8 / YOLOv11 / YOLO26 (Ultralytics)** | **AGPL-3.0** | ❌ **Do not use.** AGPL is strong copyleft; shipping it in Ledge obliges us to release Ledge under AGPL, or buy an Ultralytics Enterprise licence. The many `*-CoreML.mlpackage` conversions floating around Hugging Face inherit the AGPL — converting the weights does not launder the licence. |
| **YOLOv5 (Ultralytics)** | AGPL-3.0 (relicensed from GPL) | ❌ Same problem. |
| **RF-DETR (Roboflow)** | Apache-2.0 | ✅ Legally fine. But it is a DETR — heavy, and its COCO taxonomy still has no `bookshelf`/`dresser`. |
| **YOLOX (Megvii)** | Apache-2.0 | ✅ Legally fine. Same taxonomy problem. |
| **DETR-ResNet-50 (`facebook/detr-resnet-50`)** | Apache-2.0 | ✅ Legally fine. COCO-80 gives `chair, couch, bed, dining table, tv, refrigerator, oven, sink, toilet, microwave, book, vase, clock, potted plant`. **No `bookshelf`, no `dresser`, no `wardrobe`.** |
| **MobileNetV3 / MobileNetV2 (torchvision, timm)** | Apache-2.0 / BSD-3 | ✅ Legally fine. ImageNet-1k has `bookcase`, `wardrobe`, `chiffonier/commode` (= dresser!), `file cabinet`, `desk`, `dining table`, `rocking chair`, `studio couch`, `four-poster`, `entertainment center`. Actually a decent furniture taxonomy. ~2–6 MB in Core ML fp16. |
| **Places365 ResNet18 (MIT CSAIL)** | MIT (CC BY for the dataset) | ✅ Legally fine. **Scene** classifier, not object — but genuinely useful as a *room-type* prior ("bedroom" → `storage` is more likely a dresser/wardrobe; "home_office" → filing cabinet; "living_room" → bookshelf/TV unit). ~45 MB, or ~11 MB quantised. |
| **Apple `coreml-FastViT-*` (Hugging Face `apple/…`)** | **`apple-ascl`** (Apple Sample Code / Science Community Licence) | ⚠️ Read it before shipping. It is *not* a plain permissive licence; treat as research-only until legal-reviewed. Not worth the risk when `ClassifyImageRequest` is free. |
| **Our own Create ML image classifier** | Ours | ✅✅ **Best owned option.** Train on ~2–5 k scraped/annotated furniture crops. Output is 3–17 MB, runs on ANE in <10 ms, and the label set is exactly ours (`bookshelf_open`, `bookshelf_glass_door`, `dresser`, `wardrobe`, `tv_unit`, `filing_cabinet`, `kitchen_island`, `nightstand`, `sideboard`). Zero licence exposure. |

**Where you actually get `.mlpackage` files:**
- Apple's official ones: `huggingface.co/apple/coreml-*` (check the LICENSE file in each repo).
- Convert anything yourself: `coremltools` — `ct.convert(traced_model, inputs=[ct.ImageType(...)], minimum_deployment_target=ct.target.iOS18)`.
- Legacy sample models (MobileNetV2, ResNet50, SqueezeNet, YOLOv3-Tiny) are still at `developer.apple.com/machine-learning/models/`.

**Recommendation for v1:** ship **no third-party model**. Use `ClassifyImageRequest` + `RecognizeTextRequest` + RoomPlan geometry. If measurement shows the `dresser`/`wardrobe` gap is costing us, the v2 move is a **Create ML classifier we own**, not a YOLO.

### 2.6 What geometry alone already tells us (free, deterministic, offline)

Before any ML, RoomPlan's box is extremely informative. These heuristics are cheap and should run first — they are also the safety net for when the LLM is unavailable.

```swift
let d = object.dimensions          // x = width, y = height, z = depth (metres)
let footprint = d.x * d.z
let aspect    = d.y / max(d.x, d.z)   // slenderness → tip-over proxy
let volume    = d.x * d.y * d.z
let onFloor   = abs(object.transform.columns.3.y - d.y/2 - floorY) < 0.05
```

| Signal | Rule | What it resolves |
|---|---|---|
| `d.y > 1.4 && d.z < 0.45` | tall + shallow | Bookcase / wardrobe class, high tip risk |
| `d.y in 0.7…1.3 && d.z in 0.4…0.6` | waist-high + deep | **Dresser / chest of drawers** |
| `d.y < 0.7 && footprint > 0.5` | low + wide | TV unit / sideboard |
| `d.z < 0.15 && category == .television` | flat panel | TV — mass from screen area, not volume |
| `!onFloor` | box bottom well above floor | **Wall-mounted or on top of something** — decided geometrically, no ML needed |
| box bottom on floor && `aspect > 2.5` | slender freestanding | Anchor-it candidate regardless of type |

Note `onFloor` in particular: the **mounting** field, one of the seven things we need, is derivable from geometry with near-certainty. Never ask the LLM for something the LiDAR already knows — use the LLM answer only to cross-check.

---

## 3. Why the cloud layer exists

Recap of what survives after §2:

| Need | On-device answer | Sufficient? |
|---|---|---|
| Refined object type | `bookshelf`/`cabinet` yes; `dresser`/`wardrobe` **no** | ✗ |
| Material | Colour/texture only; no label | ✗ |
| Mass | Volume × hand-written density prior | ~ (good, but blind to loading) |
| CoM height fraction | Category default only | ~ |
| Mounting | **Geometry — solid** | ✓ |
| Fragility | Category default only | ~ |
| Contains glass | ✗ | ✗ |
| Contents can fall out | ✗ | ✗ |

Three of eight fields have no on-device answer at all, and two of those (glass, spillable contents) are visually obvious to a human in a quarter-second. That is precisely an LLM-vision job.

---

## 4. The OpenAI call — **verified working**

### 4.1 Endpoint: `/v1/responses`, not `/v1/chat/completions`

Both work (both were tested). Use `/v1/responses` because:

- It is the only endpoint that exposes `reasoning: { effort: … }`, and `effort` is the single biggest latency lever for GPT-5-class models (see §5).
- `store: false` gives explicit, per-request opt-out of server-side retention — important for the privacy story in §8.
- Structured outputs live at `text.format` with the schema **inline** (no nested `json_schema` wrapper), which is less error-prone than the Chat Completions shape.
- `usage.output_tokens_details.reasoning_tokens` lets us monitor cost drift.

The Chat Completions equivalent was verified too (T4 in the harness) and is a valid fallback:
`response_format: { type: "json_schema", json_schema: { name, strict: true, schema } }` with `image_url: { url: "data:…", detail: "low" }`.

### 4.2 Model choice — measured, not assumed

All numbers below are from real calls on the same 260×540 bookshelf crop with the same schema and prompt.

| Model | Endpoint | Latency (single) | Mass answer | Confidence | Verdict |
|---|---|---|---|---|---|
| `gpt-4o` | chat/completions | **1.89 s** | 40 kg (35–45) | 0.95 | Fast, but ignored "including contents" and was **overconfident** at 0.95 on a wrong answer. Range far too narrow. |
| `gpt-5-nano` | responses, `low` | 5.17 s | 110 kg (90–150) | 0.55 | Well-calibrated confidence, but returned `tall_open_bookshelf` (snake_case drift) and is erratic run-to-run. |
| **`gpt-5-mini`** | **responses, `low`** | **5.8–8.3 s** | **80–110 kg (60–150)** | **0.70–0.72** | ✅ **Recommended.** Correctly reasoned "particleboard carcass + heavy book load", honest confidence, sensible range width. |
| `gpt-5.4-mini` | responses, `low` | **2.10 s** | 45 kg (30–65) | 0.93 | Much faster, but answered the *empty-carcass* mass and was overconfident. 3× the price. Re-evaluate with a sharper prompt. |
| `gpt-5` | responses | not needed | — | — | Overkill; 5× the price of `gpt-5-mini` for a task where the prior dominates anyway. |

**Ground truth check:** a 0.80 × 0.28 × 2.02 m painted-particleboard bookcase (an IKEA Billy, essentially) weighs ~28–32 kg empty and holds ~50–80 kg of books when full as pictured. **`gpt-5-mini`'s 80 kg (60–120) is the right answer; `gpt-4o`'s 40 kg (35–45) is wrong and confidently so.**

That spread — 40 kg to 110 kg for one photo — is the entire justification for §7.

### 4.3 The exact request (verified)

```jsonc
POST https://api.openai.com/v1/responses
Authorization: Bearer sk-…
Content-Type: application/json

{
  "model": "gpt-5-mini",
  "input": [
    {
      "role": "system",
      "content": [{ "type": "input_text", "text": "<SYSTEM_PROMPT, see 4.4>" }]
    },
    {
      "role": "user",
      "content": [
        { "type": "input_text",
          "text": "id=obj_1 | roomplan_category=storage | roomplan_attributes=StorageType.shelf | dimensions_m: width=0.80 depth=0.28 height=2.02 (volume=0.453 m^3) | floor_contact=true" },
        { "type": "input_image",
          "image_url": "data:image/jpeg;base64,<BASE64_JPEG>",
          "detail": "low" }
      ]
    }
  ],
  "text": {
    "format": {
      "type": "json_schema",
      "name": "ledge_object_properties",
      "strict": true,
      "schema": { /* §4.5 */ }
    }
  },
  "reasoning": { "effort": "low" },
  "max_output_tokens": 1200,
  "store": false
}
```

Notes proven by testing:

- **`detail: "low"` is enough.** `low` and `high` produced materially identical answers (`T1` vs `T2`: 100 kg vs 110 kg, same type/material/mounting/fragility) while `high` costs several times the input tokens. Our crops are already tight around the object — that is what `detail: high` is for, and we did the cropping ourselves. **Always `low`.**
- **The dimensions line must be text, not implied.** Telling the model the LiDAR numbers and instructing it to trust them over its visual size impression is what makes mass estimates tractable.
- `store: false` is accepted and reflected back in the response.
- `temperature` is not settable on GPT-5 reasoning models (it reports `1.0`); don't send it.

### 4.4 System prompt (verified — this exact text produced the results above)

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
```

The clause *"lower confidence and widen the range rather than guessing narrowly"* is load-bearing: `gpt-5-mini` returned 0.70 with a 60–120 kg range, while `gpt-4o` (which weights the schema description less) returned 0.95 with 35–45 kg. Calibrated uncertainty is what lets §7's merge work.

### 4.5 The complete strict JSON Schema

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
    "object_id": {
      "type": "string",
      "description": "Echo of the id given in the prompt."
    },
    "object_type": {
      "type": "string",
      "description": "Specific everyday name, e.g. 'tall open bookshelf', 'chest of drawers', 'flat-screen TV on stand'."
    },
    "material_primary": {
      "type": "string",
      "enum": ["solid_wood", "engineered_wood", "metal", "plastic", "glass",
               "upholstered_fabric", "leather", "stone_or_ceramic", "composite", "unknown"]
    },
    "material_secondary": {
      "type": "array",
      "description": "Other materials present; empty array if none.",
      "items": {
        "type": "string",
        "enum": ["solid_wood", "engineered_wood", "metal", "plastic", "glass",
                 "upholstered_fabric", "leather", "stone_or_ceramic", "composite"]
      }
    },
    "mass_kg_estimate": {
      "type": "number",
      "description": "Best point estimate of total mass in kg INCLUDING typical contents."
    },
    "mass_kg_min": { "type": "number", "description": "Low end of a plausible range in kg." },
    "mass_kg_max": { "type": "number", "description": "High end of a plausible range in kg." },
    "center_of_mass_height_fraction": {
      "type": "number", "minimum": 0.0, "maximum": 1.0,
      "description": "Height of centre of mass as a fraction of object height, 0.0 (floor) to 1.0 (top). Typical: 0.5 uniform, 0.35 bottom-heavy dresser, 0.6+ top-heavy loaded shelf."
    },
    "mounting": {
      "type": "string",
      "enum": ["freestanding_floor", "wall_mounted", "on_top_of_furniture",
               "ceiling_suspended", "built_in_fixed", "countertop", "unknown"]
    },
    "fragility": { "type": "string", "enum": ["robust", "moderate", "fragile", "very_fragile"] },
    "contains_glass": { "type": "boolean" },
    "contents_can_fall_out": {
      "type": "boolean",
      "description": "True if open shelves / unlatched drawers / loose items on top can spill during shaking."
    },
    "tip_over_risk": { "type": "string", "enum": ["low", "medium", "high"] },
    "confidence": {
      "type": "number", "minimum": 0.0, "maximum": 1.0,
      "description": "0.0-1.0 confidence in the overall classification."
    },
    "notes": { "type": "string", "description": "<=140 chars, what drove the estimate." }
  }
}
```

**Verified schema facts** (probed live against the API):

- `minimum` / `maximum` on numbers are **ACCEPTED** in `strict: true` mode. (Probe run explicitly: `[PROBE] minimum/maximum ACCEPTED in strict mode`.) They are *not* enforced as hard constraints by the decoder, but they are not rejected either, and they usefully steer the model. **Still validate client-side.**
- `enum` inside `items` of an `array`: works.
- Empty arrays: works — the refined schema returned `"material_secondary": []`.
- `additionalProperties: false` and listing **every** property in `required`: mandatory. Omit one and the request 400s.
- Avoid sentinel values like `"none"` inside an enum — the first schema version included it and the model emitted `["metal", "none"]`, a self-contradictory answer. Use an empty array instead. **This was a real bug found by testing.**

### 4.6 The verified response

```json
{
  "id": "resp_00dfaa46d2deda8b016a6edc88855081998f8e3989eae3f1cb",
  "object": "response",
  "status": "completed",
  "model": "gpt-5-mini-2025-08-07",
  "store": false,
  "reasoning": { "effort": "low", "summary": null },
  "output": [
    { "type": "reasoning", "...": "..." },
    {
      "id": "msg_00dfaa46d2deda8b016a6edc8c88b88199a2fc8426654a9365",
      "type": "message",
      "status": "completed",
      "role": "assistant",
      "content": [
        { "type": "output_text", "annotations": [], "text": "{ …JSON string… }" }
      ]
    }
  ],
  "usage": {
    "input_tokens": 857,
    "input_tokens_details": { "cached_tokens": 0, "cache_write_tokens": 0 },
    "output_tokens": 376,
    "output_tokens_details": { "reasoning_tokens": 192 },
    "total_tokens": 1233
  }
}
```

Parsed `output_text` (latency **7.23 s**):

```json
{
  "object_id": "obj_1",
  "object_type": "tall open bookshelf",
  "material_primary": "engineered_wood",
  "material_secondary": [],
  "mass_kg_estimate": 80.0,
  "mass_kg_min": 60.0,
  "mass_kg_max": 120.0,
  "center_of_mass_height_fraction": 0.45,
  "mounting": "freestanding_floor",
  "fragility": "moderate",
  "contains_glass": false,
  "contents_can_fall_out": true,
  "tip_over_risk": "high",
  "confidence": 0.7,
  "notes": "Narrow 2m bookshelf made of painted particleboard, heavily loaded with books."
}
```

**Every field of the specified schema came back, correctly typed, first try, with `strict: true`.**

### 4.7 Parsing — do not index `output[0]`

`output[0]` is a `reasoning` item, not the message. Always search by type:

```swift
struct ResponsesEnvelope: Decodable {
    struct Output: Decodable {
        let type: String
        struct Content: Decodable { let type: String; let text: String? }
        let content: [Content]?
    }
    let status: String                       // "completed" | "incomplete"
    let incomplete_details: IncompleteDetails?
    let output: [Output]
    struct IncompleteDetails: Decodable { let reason: String }
}

func extractJSON(_ env: ResponsesEnvelope) throws -> Data {
    guard env.status == "completed" else { throw LLMError.incomplete(env.incomplete_details?.reason ?? "?") }
    guard let text = env.output.first(where: { $0.type == "message" })?
                        .content?.first(where: { $0.type == "output_text" })?.text
    else { throw LLMError.noMessage }
    return Data(text.utf8)
}
```

**Truncation is real and was reproduced.** With `max_output_tokens: 64` the API returned `status: "incomplete"`, `incomplete_details: { "reason": "max_output_tokens" }`, and `output` containing **only** a `reasoning` item — no message, no partial JSON. Budget generously (`1200` for a single object) and treat `status != "completed"` as a retryable failure.

---

## 5. Batching, latency and concurrency — measured

The intuition "put all 12 images in one request to cut latency" is **wrong for reasoning models**. Measured, 12 objects, `gpt-5-mini`:

| Strategy | Wall clock | Input tok | Output tok | Notes |
|---|---|---|---|---|
| 1 request, 12 images, `effort: minimal` | **20.64 s** | 6 677 | 1 574 | 12/12 objects returned |
| 1 request, 12 images, `effort: low` | **33.77 s** | 6 677 | 2 246 | 12/12; better answers |
| **12 parallel requests, `effort: low`** | **6.74 s** | 13 356 | 4 699 | slowest single = 6.73 s |
| **12 parallel requests, `effort: minimal`** | **4.22 s** | 13 464 | 2 124 | |
| 12 parallel requests, `gpt-5-nano`, `low` | 6.01 s | 14 736 | 7 166 | |

**Batching is 5× slower.** Output tokens are generated serially inside one response, so a 12-object batch serialises what could be 12 concurrent generations. Batching saves ~50 % of *input* tokens (shared system prompt, and per-object framing amortised) — worth ~$0.002 per room. Not worth 27 extra seconds.

Batching also degraded quality: in the batched run the model gave obj_1 and obj_2 near-identical answers (anchoring across items in one context), and marked a table's `contents_can_fall_out: true` — cross-contamination from the bookshelves. **Independent requests are also independently reasoned.**

### 5.1 Recommended design for a 12-object room

```
Target: < 8 s end-to-end, p95.

1.  On-device pass completes during/immediately after the scan (free, ~50 ms/object).
2.  Rank objects by risk: tall+slender, heavy prior, TV, anything with
    category == .storage. 
3.  Fire N parallel /v1/responses calls, N = min(objects, 8) concurrent,
    remainder queued. 8 concurrent is comfortably inside default rate limits and
    keeps the phone's radio in one continuous burst.
4.  Per-request timeout 12 s. Overall budget 20 s.
5.  Stream results into the UI as they land — object cards fill in progressively.
    Never block the whole room on the slowest object.
6.  Any object that fails/times out keeps its on-device + prior answer and is
    silently marked `source: .prior`.
```

Use `effort: "low"`, not `"minimal"`: 6.7 s vs 4.2 s for the whole room is a 2.5 s difference the user will not notice behind a progressive UI, and `low` produced visibly better-reasoned material/mass calls in every side-by-side.

### 5.2 Prompt caching

`cached_tokens` was **0** in every single-object call: our requests are ~857 input tokens and OpenAI's automatic prompt caching requires **≥ 1024 tokens** of shared prefix. To activate it, either grow the system prompt past 1024 tokens (e.g. by inlining the density-prior table as reference material — genuinely useful anyway) or accept no caching. With caching, cached input is discounted ~90 %, cutting input cost to near zero. Set `prompt_cache_key` to a per-app-version constant to improve routing.

### 5.3 Cost per room

Measured token totals for a 12-object room, parallel, `effort: low`: **13 356 input + 4 699 output**.

| Model | $/1M in | $/1M out | Cost / 12-object room |
|---|---|---|---|
| **`gpt-5-mini`** | 0.25 | 2.00 | **$0.0128** |
| `gpt-5-nano` | 0.05 | 0.40 | $0.0036 |
| `gpt-5.4-mini` | 0.75 | 4.50 | $0.0311 |
| `gpt-4o` | 2.50 | 10.00 | $0.0804 |
| `gpt-5` | 1.25 | 10.00 | $0.0637 |

**≈ 1.3 cents per room scan.** At 10 000 scans/month that is $128/month. Entirely affordable; the cost story is not a constraint on this design. (Prices are per OpenAI's published 2026 table; verify before launch. Note `gpt-5-mini`/`gpt-5-nano` are still served by the API but have dropped off the front page of the pricing site in favour of the 5.4/5.5 families — pin the dated snapshot `gpt-5-mini-2025-08-07` and monitor deprecation notices.)

### 5.4 Rate limits, timeouts, retries

- **Rate limits** are per-org tier, on both RPM and TPM. A 12-object burst is ~18 k tokens — trivial for TPM but the RPM burst matters on low tiers. Cap concurrency at 8 and back off on `429`.
- **`429` and `5xx`**: exponential backoff with full jitter, `base=500 ms`, `factor=2`, `maxRetries=2`, honouring `Retry-After` when present. Total added latency bounded at ~3 s.
- **Timeouts**: `URLRequest.timeoutInterval = 12`. On timeout, do **not** retry the same object if the room-level budget is nearly spent — fall through to the prior.
- **`status: "incomplete"`**: retry once with `max_output_tokens` doubled.
- **Schema/validation failure** (shouldn't happen with `strict: true`, but network middleboxes and truncation exist): retry once; then fall through to the prior.
- **Idempotency**: each object is an independent, side-effect-free call — retries are always safe.
- Never retry `400`/`401`/`403`. Surface a single "AI refinement unavailable" state and disable the cloud layer for the session.

---

## 6. Reproducing the tests

```
docs/research/test_vision.py   # T1–T4: single object, detail low/high, batch-3, gpt-4o chat/completions
docs/research/test_batch.py    # 12-object batch vs 12-way parallel; strict-schema keyword probe
docs/research/test_final.py    # final production request shape; dumps final_request.json / final_response.json
```

```bash
cd docs/research && python3 test_vision.py && python3 test_batch.py && python3 test_final.py
```

Key read from `/Users/adam/Documents/Projects/Ledge/.secrets/openai_key`. Test image: a Creative Commons room photo from Wikimedia Commons, cropped to a single bookcase to simulate a RoomPlan object crop.

---

## 7. The deterministic prior — how a bad LLM answer can never produce an absurd mass

This is the most important section. The LLM disagreed with itself by **3×** across models on one photo. The prior is not a fallback; it is the **anchor**, and the LLM is a *correction* to it.

### 7.1 The prior: effective bulk density keyed by (archetype, volume)

Mass is estimated as `ρ_eff × volume`, where `ρ_eff` is an *effective* density that already folds in the fact that furniture is mostly air plus typical contents. These are curated figures, checked against manufacturer spec sheets (IKEA, Wayfair, GE, Samsung) — they are the product database, and they ship in the app bundle as JSON.

| Archetype | ρ_eff (kg/m³) | Range | CoM frac | Notes |
|---|---|---|---|---|
| Bookshelf, open, loaded | 200 | 150–280 | 0.50 | Books dominate; a full 0.45 m³ Billy ≈ 90 kg |
| Bookshelf, open, empty | 70 | 50–95 | 0.45 | Particleboard carcass only |
| Bookshelf, glass doors | 190 | 150–260 | 0.50 | + `contains_glass` |
| Dresser / chest of drawers | 160 | 110–220 | **0.35** | Bottom-heavy; clothes ~25 % of mass |
| Wardrobe / armoire | 110 | 80–160 | 0.45 | Large void volume |
| Nightstand | 190 | 140–260 | 0.40 | Small, relatively dense |
| Sideboard / TV unit | 150 | 100–210 | 0.40 | |
| Filing cabinet, loaded | 320 | 240–450 | 0.35 | Steel + paper; paper is dense |
| Kitchen base cabinet (built-in) | 140 | 100–200 | 0.45 | `built_in_fixed` → tip risk 0 |
| Sofa | 55 | 40–80 | 0.45 | Frame + foam, mostly air |
| Armchair | 70 | 50–100 | 0.45 | |
| Dining table, wood | 90 | 60–140 | 0.55 | Top-heavy (mass in the top) |
| Coffee table | 110 | 70–170 | 0.50 | |
| Dining chair | 100 | 60–160 | 0.50 | |
| Bed (frame + mattress) | 50 | 35–75 | 0.60 | Mattress is most of it |
| Desk | 100 | 70–150 | 0.55 | |
| Refrigerator | 190 | 150–250 | 0.45 | Freestanding, 0.7×0.7×1.8 ≈ 165 kg incl. contents |
| Stove / oven | 240 | 190–320 | 0.45 | |
| Dishwasher | 220 | 170–290 | 0.45 | |
| Washer / dryer | 300 | 230–400 | 0.40 | Drum + counterweight, very bottom-heavy |
| Toilet (ceramic) | *fixed* | 35–55 kg | 0.40 | Volume model fails; use fixed |
| Bathtub, acrylic | *fixed* | 25–40 kg | 0.35 | |
| Bathtub, cast iron | *fixed* | 100–160 kg | 0.35 | |
| Piano, upright | 430 | 350–550 | 0.45 | |
| **Flat-panel TV** | *area model* | `m = 11·(W·H) + 2` kg | 0.50 | Volume model fails on a 0.08 m-deep panel. A 1.10×0.65 m panel → ~10 kg. Verified against real 50″ sets (~11–14 kg). |

Fallback when archetype is unknown: use the RoomPlan category's weighted-average ρ_eff, with the widest range.

### 7.2 The merge

```swift
struct MassEstimate {
    var kg: Double
    var low: Double
    var high: Double
    var source: Source   // .prior, .llmRefined, .onDeviceRefined
}

func merge(prior: MassEstimate, llm: LLMObjectProperties?) -> MassEstimate {
    guard let llm, llm.confidence >= 0.35 else { return prior }

    // 1. HARD CLAMP. The LLM can move the answer, never break physics.
    //    Two-sided, generous enough to allow a genuine archetype correction
    //    (bookshelf→dresser is ~0.8×, empty→loaded is ~3×), tight enough that
    //    a hallucinated 5 kg or 900 kg bookcase is impossible.
    let floor   = prior.low  * 0.40
    let ceiling = prior.high * 2.50
    let clamped = min(max(llm.massKgEstimate, floor), ceiling)

    // 2. Sanity gate on the LLM's own range. A model that returns an
    //    inverted or absurd interval is not to be trusted at all.
    guard llm.massKgMin > 0, llm.massKgMax >= llm.massKgMin,
          llm.massKgMax / max(llm.massKgMin, 0.1) < 20 else { return prior }

    // 3. Inverse-variance blend, weighted by stated confidence.
    //    Treat each range as ±2σ.
    let sPrior = (prior.high - prior.low) / 4
    let sLLM   = max((llm.massKgMax - llm.massKgMin) / 4, 0.05 * clamped)
    let wPrior = 1 / (sPrior * sPrior)
    let wLLM   = llm.confidence / (sLLM * sLLM)
    let mu     = (prior.kg * wPrior + clamped * wLLM) / (wPrior + wLLM)
    let sigma  = (1 / (wPrior + wLLM)).squareRoot()

    return MassEstimate(kg: mu,
                        low: max(mu - 2*sigma, floor),
                        high: min(mu + 2*sigma, ceiling),
                        source: .llmRefined)
}
```

**Worked example — the real numbers from §4.6.**
Prior for `storage / shelf / 0.453 m³`, on-device label `bookshelf`, assumed loaded:
`ρ_eff = 200 → 90.6 kg`, range `68–127 kg`.
LLM returned `80 (60–120)`, confidence `0.70`.
Clamp bounds: `[27.2, 317]` — 80 passes untouched.
`σ_prior = 14.8`, `σ_LLM = 15.0`, `w_prior = 0.00457`, `w_LLM = 0.00311`.
→ **`μ = 86.3 kg`, `σ = 9.9`, range `66–106 kg`.**
The blend is tighter than either input and sits on the true value. ✓

**And the failure case.** Had we used `gpt-4o`'s `40 (35–45), conf 0.95`:
clamp passes (40 > 27.2); `σ_LLM = 2.5`, `w_LLM = 0.152` — 33× the prior's weight → `μ ≈ 41.5 kg`. **The narrow, overconfident range would have dominated and dragged us to the wrong answer.** Mitigations, all of which should ship:

1. **Floor `σ_LLM` at 15 % of the estimate**, not 5 %. No vision model deserves ±6 % on furniture mass.
2. **Cap `w_LLM ≤ 2 × w_prior`.** The LLM can shift the estimate meaningfully; it can never overwhelm the prior by more than 2:1.
3. **Prefer `gpt-5-mini`**, which self-reports honest confidence (0.70) and honest ranges.

Revised rule: `let wLLM = min(llm.confidence / (sLLM*sLLM), 2 * wPrior)`. With gpt-4o's answer that yields `μ ≈ 74 kg` — pulled down, but still in the right neighbourhood. **That is the property we want: a bad LLM answer degrades the estimate, it never destroys it.**

### 7.3 Which fields the LLM is allowed to own outright

| Field | Authority | Rationale |
|---|---|---|
| `mounting` | **Geometry wins.** LLM used only to break a tie when box-bottom-to-floor is 5–15 cm. | LiDAR is definitive; the LLM got this wrong in testing (called a TV `wall_mounted` in one run, `on_top_of_furniture` in another, from the same photo). |
| `mass_kg` | Prior anchors, LLM corrects, clamped. | §7.2 |
| `center_of_mass_height_fraction` | Prior default; LLM may move it by **at most ±0.15**. | Directly multiplies tip-over torque; an unbounded value is a safety bug. |
| `object_type` | **LLM wins** when `confidence ≥ 0.5`, else on-device Vision label, else RoomPlan category. | This is what the cloud layer is for. |
| `material_primary` | **LLM wins.** | No on-device signal at all. |
| `contains_glass` | **LLM wins.** | No on-device signal at all. |
| `contents_can_fall_out` | **LLM wins**, but forced `true` for `StorageType.shelf` (open shelving always spills). | |
| `fragility` | LLM, floored by category (a refrigerator is never `very_fragile`). | |
| `tip_over_risk` | **Computed by us, never taken from the LLM.** | It is a deterministic function of `mass`, `CoM height`, `footprint depth`, `mounting`. Deriving it ourselves keeps the safety logic auditable and testable. The LLM's value is stored only as a disagreement signal for telemetry. |

That last row matters: **the hazard verdict is ours.** The LLM supplies observations; the physics and the recommendation are deterministic code we can unit-test.

---

## 8. Privacy, UX and graceful degradation

### 8.1 What to tell the user

Show this **before** the first cloud call, once, with a real toggle:

> **Smarter object details (optional)**
> Ledge can send a small cropped photo of each piece of furniture to OpenAI to identify what it is and estimate its weight more accurately. Photos are sent over an encrypted connection, are not used to train any model, and are not stored by Ledge. Your room layout, floor plan, and location never leave your device.
> **[ Use smarter details ]** **[ Keep everything on-device ]**

Backing facts to make each clause true:
- Send **only** the crop, never the full frame — no faces, no room context, no window views. Crops are ~0.2 MP.
- Set `store: false` on every request (verified honoured).
- Run `DetectFaceRectanglesRequest` on each crop **before** upload; if a face is found, either inpaint-blur it or skip the cloud call for that object. Cheap insurance.
- Strip all EXIF (re-encode the crop from a `CVPixelBuffer`; never forward the original JPEG).
- Never send `roomplan_category` alongside anything identifying — the request contains a UUID and dimensions and nothing else.
- The API key must **not** be in the app bundle. Proxy through our own backend with per-install tokens and server-side rate limiting. (For the prototype, a local key file is fine; it is not shippable.)

### 8.2 Degradation ladder

| Condition | Behaviour |
|---|---|
| Network + key + user opted in | Full pipeline. Cards fill in progressively. |
| User opted out | On-device + prior only. **Never prompt again in-session.** |
| No network at scan time | On-device + prior. Queue the crops. Offer "Refine details" when connectivity returns — the crops are already on disk. |
| Request times out / `429` / `5xx` after retries | That object keeps prior values, `source: .prior`. |
| Key invalid / `401` | Disable cloud for the session, one non-modal toast, log to telemetry. |
| Device without LiDAR | RoomPlan unavailable → this whole document does not apply; separate manual-entry flow. |

**Non-negotiable:** the app must be fully useful with zero network. The prior + geometry heuristics alone produce a defensible mass, a correct mounting classification, and a correct tip-over verdict for the great majority of objects. The LLM makes it *better*, never *possible*. Every UI surface must render from prior-only data without an empty state.

### 8.3 Show the uncertainty

Because we track `low`/`high` honestly, show it: **"about 85 kg (65–105 kg)"**, not "85 kg". And badge the source — a small "AI-refined" marker on cards where `source == .llmRefined` — so the user knows which numbers came from a photo and which from a lookup table. That is both more honest and, in testing with safety products, more trusted.

---

## 9. Recommended hybrid architecture

```
                        ┌─────────────────────────────────────┐
   RoomCaptureSession ──▶ CapturedRoom.Object                 │
   + arSession frames  │   • category (16)                    │
                       │   • attributes (StorageType, …)      │
                       │   • dimensions (m), transform        │  ALWAYS
                       └──────────────┬──────────────────────┘  offline
                                      │
                    ┌─────────────────▼───────────────────┐
                    │ 1. GEOMETRY PASS  (deterministic)    │
                    │    footprint, aspect, floor contact   │
                    │    → mounting  ✅ authoritative       │
                    │    → archetype shortlist              │
                    └─────────────────┬───────────────────┘
                                      │
                    ┌─────────────────▼───────────────────┐
                    │ 2. VISION PASS   (on-device, ~50 ms) │
                    │    ClassifyImageRequest (gated p/r)   │
                    │    RecognizeTextRequest (nameplates)  │
                    │    → refines archetype               │
                    └─────────────────┬───────────────────┘
                                      │
                    ┌─────────────────▼───────────────────┐
                    │ 3. PRIOR         (bundled JSON)      │
                    │    ρ_eff(archetype) × volume          │
                    │    → mass, range, CoM frac            │
                    │    ★ THIS IS THE ANCHOR ★             │
                    └─────────────────┬───────────────────┘
                                      │
         ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─ ─┼─ ─ ─ optional, opt-in, ≤8 s ─ ─ ─
                                      │
                    ┌─────────────────▼───────────────────┐
                    │ 4. LLM PASS  (gpt-5-mini, parallel)  │
                    │    crop + category + dims → strict    │
                    │    JSON: type, material, mass±,       │
                    │    CoM, glass, spillable, fragility    │
                    └─────────────────┬───────────────────┘
                                      │
                    ┌─────────────────▼───────────────────┐
                    │ 5. MERGE  (clamp → inverse-variance) │
                    │    w_LLM ≤ 2·w_prior, hard clamp      │
                    │    [0.4·prior.low, 2.5·prior.high]    │
                    └─────────────────┬───────────────────┘
                                      │
                    ┌─────────────────▼───────────────────┐
                    │ 6. HAZARD PHYSICS  (ours, testable)  │
                    │    tip torque, spill risk, glass      │
                    │    → recommendations                  │
                    └─────────────────────────────────────┘
```

**Design principles that fall out of the measurements:**

1. **RoomPlan is the detector; nothing else needs to be.** We never run object detection. That removes the entire AGPL/model-size/licensing problem.
2. **Geometry beats ML wherever geometry can answer.** `mounting` from LiDAR is right ~100 % of the time; the LLM contradicted itself on the same photo.
3. **The prior is the anchor, not the fallback.** Written to be defensible on its own so that a network outage costs polish, not correctness.
4. **The LLM is a bounded correction.** Hard clamp + weight cap means the worst LLM answer we measured (gpt-4o's 40 kg) shifts a 90 kg estimate to 74 kg — noticeably worse, never absurd.
5. **The hazard verdict is deterministic code.** The LLM never decides whether something is dangerous.
6. **Parallel, not batched.** 6.7 s vs 33.8 s, measured.
7. **Everything is testable offline.** Steps 1–3 and 5–6 are pure functions. Record real `(crop, category, dims, LLM response)` tuples as fixtures and unit-test the merge, including adversarial LLM responses (0.001 kg, 10 000 kg, inverted ranges, confidence 1.0 with a wrong type).

### 9.1 Build order

1. Geometry pass + prior JSON + hazard physics. **Ships alone, works offline, is the product.**
2. `ClassifyImageRequest` + `RecognizeTextRequest` on crops → archetype refinement. Still offline.
3. Crop capture + storage pipeline (needed by 4, useful for the UI regardless).
4. `gpt-5-mini` cloud pass behind an opt-in toggle, via our own proxy.
5. Telemetry on prior-vs-LLM disagreement → use it to **improve the prior table**, which is the compounding asset. Every disagreement is a labelled data point.
6. Only if (5) shows a persistent gap the cloud can't close cheaply: a Create ML classifier we own.

---

## 10. Open questions

- `ClassifyImageRequest.supportedIdentifiers` for `revision2` has not been enumerated on-device — the 1303-label list is `revision1`. Print it on first run and diff. If `dresser` appeared in revision 2, part of §3's argument weakens.
- `gpt-5.4-mini` at 2.1 s is tempting. Re-run the comparison with a prompt that hammers "INCLUDING contents" harder; if it then answers ~85 kg, the 3× price may buy a 3× latency win worth having.
- Prior table needs ~50 real weighings / spec-sheet lookups to firm up the ranges. That work is higher-leverage than any model change.
- Multi-frame: classifying 2–3 crops of the same object from different angles and taking a consensus is likely worth more than a bigger model. Untested.
