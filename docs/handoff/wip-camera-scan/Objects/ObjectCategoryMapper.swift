import Foundation

/// Maps whatever the on-device classifier said, plus the measured box, onto
/// **one of RoomPlan's sixteen category strings** — and nothing else.
///
/// This constraint is not stylistic. `ObjectType.candidates(forRoomPlanCategory:)`
/// switches on exactly sixteen strings and returns `[.unknown]` for anything
/// else, and `.unknown` has no usable density prior, no default mounting worth
/// having, and no dimensional refinement ladder. A camera scanner that emitted
/// `"bookcase"` would produce objects the whole downstream pipeline silently
/// treats as unidentifiable.
///
/// So: the label vocabulary is funnelled into the sixteen words, and where the
/// classifier is unsure a **shape router** picks the widest defensible bucket
/// from the box alone — `storage` for a tall deep-enough box, which
/// `CapturedRoomConverter.classify` then splits dimensionally into bookshelf /
/// wardrobe / dresser exactly as it already does for RoomPlan. Where neither
/// can answer, the answer is *nothing*: the object is emitted with `.low`
/// confidence and the converter's existing 0.5 floor drops it into
/// `droppedObjectCount`. We do not invent a category to keep a box.
public enum ObjectCategoryMapper {

    /// The only strings `RawObject.category` may ever hold.
    public static let roomPlanCategories: Set<String> = [
        "storage", "refrigerator", "stove", "bed", "sink", "washerDryer",
        "toilet", "bathtub", "oven", "dishwasher", "table", "sofa", "chair",
        "fireplace", "television", "stairs",
    ]

    public struct Decision: Sendable, Hashable {
        /// One of `roomPlanCategories`, or nil when nothing defensible could be
        /// said.
        public var category: String?
        /// True when the label was ignored and the box decided.
        public var usedShapeRouter: Bool
        /// 0…1, how much the decision is worth.
        public var confidence: Float
        /// Why, for the object detail sheet.
        public var reason: String

        public init(
            category: String?, usedShapeRouter: Bool, confidence: Float, reason: String
        ) {
            self.category = category
            self.usedShapeRouter = usedShapeRouter
            self.confidence = confidence
            self.reason = reason
        }
    }

    // MARK: - Labels

    /// Classifier vocabulary → RoomPlan word. Covers the Vision/ImageNet and
    /// COCO furniture labels an on-device pass actually returns; spelled out
    /// rather than fuzzy-matched so a new label can only ever fall through to
    /// the shape router, never land on the wrong word.
    static let labelMap: [String: String] = [
        // Storage
        "bookcase": "storage", "bookshelf": "storage", "book shelf": "storage",
        "shelf": "storage", "shelving unit": "storage", "shelves": "storage",
        "wardrobe": "storage", "closet": "storage", "armoire": "storage",
        "chest of drawers": "storage", "chest": "storage", "chiffonier": "storage",
        "dresser": "storage", "commode": "storage", "sideboard": "storage",
        "cabinet": "storage", "china cabinet": "storage", "file cabinet": "storage",
        "filing cabinet": "storage", "cupboard": "storage", "credenza": "storage",
        "entertainment center": "storage", "tv stand": "storage",
        "nightstand": "storage", "bedside table": "storage", "drawer": "storage",
        "storage bin": "storage", "trunk": "storage", "crate": "storage",
        "box": "storage", "locker": "storage",

        // Seating and surfaces
        "sofa": "sofa", "couch": "sofa", "studio couch": "sofa", "settee": "sofa",
        "loveseat": "sofa", "sectional": "sofa",
        "chair": "chair", "armchair": "chair", "rocking chair": "chair",
        "office chair": "chair", "swivel chair": "chair", "barber chair": "chair",
        "folding chair": "chair", "stool": "chair", "bench": "chair",
        "table": "table", "dining table": "table", "desk": "table",
        "coffee table": "table", "console table": "table", "workbench": "table",

        // Beds
        "bed": "bed", "bunk bed": "bed", "four poster": "bed", "day bed": "bed",
        "mattress": "bed", "crib": "bed", "cradle": "bed", "cot": "bed",
        "bassinet": "bed",

        // Displays
        "television": "television", "tv": "television", "tv monitor": "television",
        "monitor": "television", "screen": "television", "display": "television",
        "home theater": "television", "computer monitor": "television",

        // Appliances and fixtures
        "refrigerator": "refrigerator", "fridge": "refrigerator",
        "icebox": "refrigerator", "freezer": "refrigerator",
        "stove": "stove", "range": "stove", "cooker": "stove", "cooktop": "stove",
        "oven": "oven", "wall oven": "oven",
        "dishwasher": "dishwasher",
        "washer": "washerDryer", "washing machine": "washerDryer",
        "dryer": "washerDryer", "tumble dryer": "washerDryer",
        "clothes dryer": "washerDryer", "laundry machine": "washerDryer",
        "toilet": "toilet", "toilet seat": "toilet", "loo": "toilet",
        "sink": "sink", "washbasin": "sink", "basin": "sink", "washstand": "sink",
        "bathtub": "bathtub", "tub": "bathtub", "bath": "bathtub",
        "shower": "bathtub",
        "fireplace": "fireplace", "hearth": "fireplace", "stove fireplace": "fireplace",
        "stairs": "stairs", "staircase": "stairs", "stairway": "stairs",
        "steps": "stairs",
    ]

    /// Labels that mean "this is not furniture". A confident one of these stops
    /// the shape router: a tall narrow box the classifier is sure is a floor
    /// lamp must not become a bookcase with a bookcase's mass.
    static let nonFurnitureLabels: Set<String> = [
        "lamp", "floor lamp", "table lamp", "lampshade", "light", "chandelier",
        "plant", "potted plant", "houseplant", "pot", "flowerpot", "vase",
        "picture", "painting", "framed picture", "poster", "photo", "frame",
        "mirror", "clock", "wall clock", "curtain", "window", "door", "rug",
        "carpet", "person", "dog", "cat", "book", "laptop", "keyboard",
        "backpack", "pillow", "cushion", "blanket", "towel", "bottle", "cup",
        "bowl", "speaker", "radiator", "fan", "guitar", "suitcase", "bicycle",
        "microwave", "toaster", "kettle", "printer",
    ]

    /// Normalised form of a classifier label.
    public static func normalise(_ label: String) -> String {
        let lowered = label.lowercased()
        var out = ""
        out.reserveCapacity(lowered.count)
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else if scalar == "," {
                break                                   // ImageNet's "sofa, couch"
            } else {
                out.append(" ")
            }
        }
        return out.split(separator: " ").joined(separator: " ")
    }

    /// The RoomPlan word for a classifier label, or nil.
    public static func category(forLabel label: String) -> String? {
        let key = normalise(label)
        if let direct = labelMap[key] { return direct }
        // Compound labels ("wooden bookcase", "leather sofa") resolve on their
        // last word, which is the head noun in English.
        if let last = key.split(separator: " ").last, let tail = labelMap[String(last)] {
            return tail
        }
        return nil
    }

    public static func isNonFurniture(_ label: String) -> Bool {
        let key = normalise(label)
        if nonFurnitureLabels.contains(key) { return true }
        if let last = key.split(separator: " ").last {
            return nonFurnitureLabels.contains(String(last))
        }
        return false
    }

    // MARK: - The shape router

    /// The widest defensible RoomPlan word for a box alone.
    ///
    /// Ordered most-specific first. Every branch is a shape a person could
    /// justify out loud, and the fall-through is nil rather than a guess.
    public static func category(
        width: Float, height: Float, depth: Float, baseHeight: Float
    ) -> (category: String, reason: String)? {
        let w = max(width, depth), d = min(width, depth)
        let footprint = w * d
        let onFloor = baseHeight <= 0.12

        // A bed is the one piece of furniture with a footprint nothing else has.
        if onFloor, w >= 1.75, d >= 0.80, height <= 0.90 {
            return ("bed", "Low, and over 1.7 m long by 0.8 m wide — a bed's footprint.")
        }
        // Wide, deep and seat-height.
        if onFloor, w >= 1.35, d >= 0.65, height >= 0.55, height <= 1.15 {
            return ("sofa", "Wide, deep and seat height.")
        }
        // A thin panel standing off the floor is a screen.
        if baseHeight >= 0.30, d <= 0.30, w >= 0.55, height >= 0.28, height <= 1.05, w > height {
            return ("television", "A wide thin panel raised off the floor.")
        }
        // Tall and substantial: shelving, a wardrobe, a chest, a fridge. The
        // converter's own ladder splits `storage` dimensionally from here.
        if height >= 1.20, footprint >= 0.16 {
            return ("storage",
                    String(format: "%.1f m tall with a %.2f m² footprint — a case good.",
                           height, footprint))
        }
        // A surface you put things on: broad, and not deeper than it is tall.
        if height >= 0.35, height <= 0.85, footprint >= 0.55, (d >= 0.55 || height < 0.70) {
            return ("table", "Broad and low — a work or dining surface.")
        }
        // Seat height with a back.
        if height >= 0.70, height <= 1.35, footprint <= 0.60, w <= 0.95, onFloor {
            return ("chair", "Chair proportions — a small footprint under a metre tall.")
        }
        // Waist-high and boxy.
        if height >= 0.35, height <= 1.20, d >= 0.25, footprint >= 0.15 {
            return ("storage", "Waist-high and boxy — a chest, a cabinet or a unit.")
        }
        return nil
    }

    // MARK: - Entry point

    /// Decides the category for one lifted track.
    public static func decide(
        label: String?,
        labelConfidence: Float,
        width: Float,
        height: Float,
        depth: Float,
        baseHeight: Float,
        minimumLabelConfidence: Float = 0.35
    ) -> Decision {
        if let label, labelConfidence >= minimumLabelConfidence {
            if let category = category(forLabel: label) {
                return Decision(
                    category: category, usedShapeRouter: false,
                    confidence: min(1, 0.55 + labelConfidence * 0.45),
                    reason: "Recognised as \(normalise(label)).")
            }
            if isNonFurniture(label) {
                return Decision(
                    category: nil, usedShapeRouter: false, confidence: labelConfidence,
                    reason: "Recognised as \(normalise(label)), which isn't furniture we simulate.")
            }
        }
        if let routed = category(width: width, height: height, depth: depth, baseHeight: baseHeight) {
            return Decision(
                category: routed.category, usedShapeRouter: true,
                confidence: 0.45, reason: routed.reason)
        }
        return Decision(
            category: nil, usedShapeRouter: true, confidence: 0.2,
            reason: "We saw something here but couldn't tell what it was.")
    }
}
