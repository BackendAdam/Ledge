//
//  OnboardingHeroes.swift
//  Ledge — Features / Onboarding
//
//  The three hero artifacts of SPEC §1.4 S-02. They are the reason the carousel
//  works: a static icon cannot say "your furniture falls over", and a stock
//  illustration would be a promise the app has to keep. These are drawn from the
//  same geometry the app actually simulates — the isometric room is the shape of
//  `RoomFixtures.dangerousBedroom` at its real dimensions in metres, and the
//  bookcase topples about its front bottom edge the way the rigid-block solver
//  says it does.
//
//  Every hero is a pure function of one number, `phase` ∈ [0, 1). No timers, no
//  state, no animation modifiers. `LoopingIllustration` supplies the phase and is
//  the only thing that knows about time — which is what makes Reduce Motion a
//  one-line concern (freeze the phase) rather than a rewrite.
//

import SwiftUI

// MARK: - Geometry

/// A point in the illustration's own coordinate space.
///
/// Deliberately `Double` rather than `CGPoint`: every one of these is the result
/// of trigonometry on a phase, and mixing `CGFloat` into those expressions costs
/// readability for nothing. It converts at the one place it has to — the `Path`.
private struct P {
    var x: Double
    var y: Double

    init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    var cg: CGPoint { CGPoint(x: x, y: y) }

    /// Clockwise on screen, which is how a body falls to the right.
    func rotated(about pivot: P, by radians: Double) -> P {
        let dx = x - pivot.x
        let dy = y - pivot.y
        let c = cos(radians), s = sin(radians)
        return P(pivot.x + dx * c - dy * s, pivot.y + dx * s + dy * c)
    }
}

/// The 30° isometric used by the room hero.
///
/// x runs right-and-down, z runs left-and-down, y runs straight up — the same
/// projection the room viewer's overview camera uses, so the onboarding and the
/// app agree about what a room looks like.
private struct IsometricProjection {
    let scale: Double
    let originX: Double
    let originY: Double

    private static let cos30 = 0.866_025_4
    private static let sin30 = 0.5

    func point(_ x: Double, _ y: Double, _ z: Double) -> CGPoint {
        let sx = (x - z) * Self.cos30
        let sy = (x + z) * Self.sin30 - y
        return CGPoint(x: originX + sx * scale, y: originY + sy * scale)
    }
}

private extension Path {

    /// A polyline drawn only `progress` of the way along its own length, so a
    /// shape can appear to be *drawn* rather than to appear.
    static func partial(_ points: [CGPoint], closed: Bool, progress: Double) -> Path {
        var path = Path()
        guard points.count > 1, progress > 0 else { return path }

        var segments = Array(zip(points, points.dropFirst()))
        if closed, let first = points.first, let last = points.last {
            segments.append((last, first))
        }

        let lengths = segments.map { hypot(Double($1.x - $0.x), Double($1.y - $0.y)) }
        let total = lengths.reduce(0, +)
        guard total > 0 else { return path }

        let target = total * min(1, progress)
        var travelled = 0.0

        path.move(to: points[0])
        for (index, segment) in segments.enumerated() {
            let length = lengths[index]
            if travelled + length <= target {
                path.addLine(to: segment.1)
                travelled += length
            } else {
                let remaining = max(0, target - travelled)
                let fraction = length > 0 ? remaining / length : 0
                let x = Double(segment.0.x) + Double(segment.1.x - segment.0.x) * fraction
                let y = Double(segment.0.y) + Double(segment.1.y - segment.0.y) * fraction
                path.addLine(to: CGPoint(x: x, y: y))
                break
            }
        }
        return path
    }

    static func quad(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Path {
        var path = Path()
        path.move(to: a)
        path.addLine(to: b)
        path.addLine(to: c)
        path.addLine(to: d)
        path.closeSubpath()
        return path
    }

    static func quad(_ a: P, _ b: P, _ c: P, _ d: P) -> Path {
        quad(a.cg, b.cg, c.cg, d.cg)
    }
}

private func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
    a + (b - a) * min(1, max(0, t))
}

// MARK: - Hero 1 — the room assembling itself

/// A wireframe room that builds itself: the floor outline draws, the two far
/// walls rise, a LiDAR sweep crosses the space, and the furniture grows up out
/// of the floor one piece at a time.
///
/// The furniture is the bedroom fixture's real footprint — bed, tall bookcase,
/// nightstand, dresser, floor lamp — at its real size in metres.
struct RoomAssemblyHero: View {

    let phase: Double

    /// Footprints in metres: centre (x, z), then width, height, depth, with the
    /// fixture's yaw already applied.
    private static let furniture: [(x: Double, z: Double, w: Double, h: Double, d: Double)] = [
        (-1.55, -1.20, 0.30, 1.90, 0.80),   // the tall bookcase
        (-0.95, -1.55, 0.45, 0.60, 0.40),   // nightstand
        (0.00, -0.90, 1.55, 0.60, 2.05),    // bed
        (-1.80, 0.90, 0.35, 1.65, 0.35),    // floor lamp
        (1.50, 1.00, 0.50, 0.85, 1.40),     // dresser
    ]

    private static let roomWidth = 4.2
    private static let roomDepth = 3.6
    private static let roomHeight = 2.45

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            let veil = Ease.loopVeil(phase, headEnd: 0.05, tailStart: 0.94)
            guard veil > 0.001, size.width > 0, size.height > 0 else { return }

            let width = Double(size.width)
            let height = Double(size.height)
            // The projected room is ~6.8 units wide and ~6.4 tall. Fitting it
            // inside the canvas leaves a dead band under the headline on a tall
            // phone, so it is fitted to a *narrower* box than the canvas and
            // allowed to bleed off the sides — which is the Zip pattern anyway.
            let iso = IsometricProjection(
                scale: min(width / 6.2, height / 6.5),
                originX: width / 2,
                originY: height * 0.56)

            context.opacity = veil
            draw(in: &context, iso: iso, veil: veil)
        }
    }

    private func draw(in context: inout GraphicsContext, iso: IsometricProjection, veil: Double) {
        let hw = Self.roomWidth / 2
        let hd = Self.roomDepth / 2

        let floorProgress = Ease.out(Ease.ramp(phase, 0.03, 0.26))
        let wallProgress = Ease.out(Ease.ramp(phase, 0.20, 0.44))

        // ── Floor plate ─────────────────────────────────────────────────
        let corners = [
            iso.point(-hw, 0, -hd), iso.point(hw, 0, -hd),
            iso.point(hw, 0, hd), iso.point(-hw, 0, hd),
        ]
        if floorProgress >= 1 {
            context.fill(Path.quad(corners[0], corners[1], corners[2], corners[3]),
                         with: .color(LedgeColor.primary.opacity(0.16)))
        }
        context.stroke(Path.partial(corners, closed: true, progress: floorProgress),
                       with: .color(LedgeColor.primarySoft.opacity(0.85)),
                       style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))

        // A half-metre grid, so the plate reads as measured rather than drawn.
        if floorProgress > 0.6 {
            var grid = Path()
            var offset = -hw + 0.7
            while offset < hw {
                grid.move(to: iso.point(offset, 0, -hd))
                grid.addLine(to: iso.point(offset, 0, hd))
                offset += 0.7
            }
            offset = -hd + 0.7
            while offset < hd {
                grid.move(to: iso.point(-hw, 0, offset))
                grid.addLine(to: iso.point(hw, 0, offset))
                offset += 0.7
            }
            context.stroke(grid,
                           with: .color(LedgeColor.primarySoft.opacity(0.16 * floorProgress)),
                           lineWidth: 0.75)
        }

        // ── The two far walls ───────────────────────────────────────────
        if wallProgress > 0 {
            let top = Self.roomHeight * wallProgress
            let north = Path.quad(iso.point(-hw, 0, -hd), iso.point(hw, 0, -hd),
                                  iso.point(hw, top, -hd), iso.point(-hw, top, -hd))
            let west = Path.quad(iso.point(-hw, 0, -hd), iso.point(-hw, 0, hd),
                                 iso.point(-hw, top, hd), iso.point(-hw, top, -hd))
            context.fill(north, with: .color(LedgeColor.primary.opacity(0.22)))
            context.fill(west, with: .color(LedgeColor.primary.opacity(0.15)))
            context.stroke(north, with: .color(LedgeColor.primarySoft.opacity(0.7)), lineWidth: 1)
            context.stroke(west, with: .color(LedgeColor.primarySoft.opacity(0.7)), lineWidth: 1)
        }

        // ── The LiDAR sweep ─────────────────────────────────────────────
        let sweep = Ease.ramp(phase, 0.10, 0.56)
        if sweep > 0, sweep < 1 {
            let x = lerp(-hw, hw, sweep)
            let fade = sin(sweep * .pi)
            let top = Self.roomHeight * max(wallProgress, 0.15)
            let plane = Path.quad(iso.point(x, 0, -hd), iso.point(x, 0, hd),
                                  iso.point(x, top, hd), iso.point(x, top, -hd))
            // Outline only. A lime fill at any alpha over the ink field reads as
            // a murky brown panel rather than as a beam of light.
            context.stroke(plane, with: .color(LedgeColor.accent.opacity(0.8 * fade)), lineWidth: 1.5)
        }

        // ── Furniture, back to front ────────────────────────────────────
        for (index, piece) in Self.furniture.enumerated() {
            let start = 0.40 + Double(index) * 0.075
            let appear = Ease.out(Ease.ramp(phase, start, start + 0.16))
            guard appear > 0.001 else { continue }
            drawBox(in: &context, iso: iso, piece: piece, appear: appear, veil: veil)
        }
    }

    private func drawBox(
        in context: inout GraphicsContext,
        iso: IsometricProjection,
        piece: (x: Double, z: Double, w: Double, h: Double, d: Double),
        appear: Double,
        veil: Double
    ) {
        let x0 = piece.x - piece.w / 2, x1 = piece.x + piece.w / 2
        let z0 = piece.z - piece.d / 2, z1 = piece.z + piece.d / 2
        let top = piece.h * appear

        let right = Path.quad(iso.point(x1, 0, z0), iso.point(x1, 0, z1),
                              iso.point(x1, top, z1), iso.point(x1, top, z0))
        let front = Path.quad(iso.point(x0, 0, z1), iso.point(x1, 0, z1),
                              iso.point(x1, top, z1), iso.point(x0, top, z1))
        let lid = Path.quad(iso.point(x0, top, z0), iso.point(x1, top, z0),
                            iso.point(x1, top, z1), iso.point(x0, top, z1))

        // The veil has to be reapplied rather than overwritten — the loop's fade
        // is a property of the whole frame, the appearance is a property of this
        // one box.
        context.opacity = veil * appear
        context.fill(right, with: .color(LedgeColor.primary.opacity(0.60)))
        context.fill(front, with: .color(LedgeColor.primary.opacity(0.45)))
        context.fill(lid, with: .color(LedgeColor.primarySoft.opacity(0.32)))
        for face in [right, front, lid] {
            context.stroke(face, with: .color(LedgeColor.primarySoft.opacity(0.9)), lineWidth: 1)
        }
        context.opacity = veil
    }
}

// MARK: - Hero 2 — the bookcase toppling

/// A tall bookcase beside a bed. The ground shakes, the bookcase goes over about
/// its front bottom edge, spills its shelves across the pillow, and stays there.
///
/// This is the app's headline finding rendered as a drawing: it is what
/// `RoomFixtures.dangerousBedroom` returns at intensity VIII, and it is why the
/// second page's headline is "Watch what falls".
struct TopplingHero: View {

    let phase: Double

    /// When the bookcase starts to go, and when it lands.
    static let fallStart = 0.20
    static let fallEnd = 0.52
    /// It comes to rest against the mattress rather than flat on the floor.
    static let maxAngle = 74.0 * .pi / 180
    /// Where the shelves let go of their books.
    static let detach = 0.36

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            let veil = Ease.loopVeil(phase, headEnd: 0.05, tailStart: 0.90)
            guard veil > 0.001, size.width > 0, size.height > 0 else { return }
            context.opacity = veil

            // The scene has a fixed aspect — a bookcase drawn into whatever
            // rectangle the layout happens to hand over would be a different
            // bookcase on every phone. So it is drawn into a stage of fixed
            // proportion, scaled up until it fills the canvas vertically and
            // allowed to run off the right-hand edge: the bookcase and the head
            // of the bed are the subject, and the foot of the bed is not.
            let width = Double(size.width)
            let height = Double(size.height)
            let stageWidth = min(width * 1.50, height * 1.45)
            let stageHeight = stageWidth / 1.45
            // Biased upwards, not centred: the scene should sit close under the
            // headline and bleed off the bottom edge behind the CTA, rather than
            // float in the middle with a dead band above it.
            context.translateBy(x: (width - stageWidth) / 2,
                                y: (height - stageHeight) * 0.12)
            draw(in: &context, width: stageWidth, height: stageHeight)
        }
    }

    private func draw(in context: inout GraphicsContext, width w: Double, height h: Double) {
        let floorY = h * 0.84

        // ── Ground motion ───────────────────────────────────────────────
        // A short burst: builds, peaks while the bookcase is going over, decays.
        let envelope = min(Ease.smooth(phase, 0.06, 0.22), 1 - Ease.smooth(phase, 0.46, 0.72))
        let shake = envelope * w * 0.012 * sin(phase * 2 * .pi * 11)
        context.translateBy(x: shake, y: 0)

        // ── Floor ───────────────────────────────────────────────────────
        var floor = Path()
        floor.move(to: P(-w * 0.1, floorY).cg)
        floor.addLine(to: P(w * 1.1, floorY).cg)
        context.stroke(floor, with: .color(LedgeColor.primarySoft.opacity(0.5)), lineWidth: 1.5)

        var hatch = Path()
        var x = -w * 0.05
        while x < w * 1.1 {
            hatch.move(to: P(x, floorY).cg)
            hatch.addLine(to: P(x - h * 0.028, floorY + h * 0.028).cg)
            x += w * 0.045
        }
        context.stroke(hatch, with: .color(LedgeColor.primarySoft.opacity(0.18)), lineWidth: 1)

        // ── The bed ─────────────────────────────────────────────────────
        let bedHeight = h * 0.16
        let bed = Path(roundedRect: CGRect(x: w * 0.50, y: floorY - bedHeight,
                                           width: w * 0.58, height: bedHeight),
                       cornerRadius: LedgeRadius.xs)
        context.fill(bed, with: .color(LedgeColor.primary.opacity(0.34)))
        context.stroke(bed, with: .color(LedgeColor.primarySoft.opacity(0.7)), lineWidth: 1.25)

        let pillow = Path(roundedRect: CGRect(x: w * 0.53, y: floorY - bedHeight - h * 0.05,
                                              width: w * 0.15, height: h * 0.05),
                          cornerRadius: LedgeRadius.xs)
        context.fill(pillow, with: .color(LedgeColor.primarySoft.opacity(0.5)))

        // ── The bookcase ────────────────────────────────────────────────
        let caseWidth = w * 0.20
        let caseHeight = h * 0.56
        let pivot = P(w * 0.44, floorY)
        let angle = Self.angle(at: phase)

        let left = pivot.x - caseWidth
        let top = pivot.y - caseHeight
        let carcassCorners = [
            P(left, top), P(pivot.x, top), P(pivot.x, pivot.y), P(left, pivot.y),
        ].map { $0.rotated(about: pivot, by: angle) }

        let isFalling = angle > 0.05
        let stroke = isFalling ? LedgeColor.riskSevereSurface : LedgeColor.primarySoft
        let carcass = Path.quad(carcassCorners[0], carcassCorners[1],
                                carcassCorners[2], carcassCorners[3])
        context.fill(carcass, with: .color(LedgeColor.primary.opacity(isFalling ? 0.62 : 0.34)))
        context.stroke(carcass, with: .color(stroke.opacity(0.95)), lineWidth: 1.75)

        var shelves = Path()
        for index in 1...3 {
            let y = top + caseHeight * Double(index) / 4
            shelves.move(to: P(left, y).rotated(about: pivot, by: angle).cg)
            shelves.addLine(to: P(pivot.x, y).rotated(about: pivot, by: angle).cg)
        }
        context.stroke(shelves, with: .color(stroke.opacity(0.55)), lineWidth: 1)

        // ── Books ───────────────────────────────────────────────────────
        drawBooks(in: &context, left: left, top: top,
                  caseWidth: caseWidth, caseHeight: caseHeight,
                  pivot: pivot, floorY: floorY, bedHeight: bedHeight, w: w, h: h)

        // ── Impact ──────────────────────────────────────────────────────
        let impact = Ease.ramp(phase, Self.fallEnd, Self.fallEnd + 0.16)
        if impact > 0, impact < 1 {
            let contact = P(left, top).rotated(about: pivot, by: angle)
            let fade = 1 - impact
            for ring in 0..<3 {
                let radius = (Double(ring) * 0.35 + impact) * w * 0.10
                var arc = Path()
                arc.addArc(center: contact.cg, radius: radius,
                           startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false)
                context.stroke(arc,
                               with: .color(LedgeColor.accent.opacity(0.7 * fade)),
                               lineWidth: 1.5)
            }
        }
    }

    /// The rotation of the carcass at a given phase, including the small
    /// overshoot-and-settle a real body has when it lands on a mattress.
    static func angle(at phase: Double) -> Double {
        guard phase > fallStart else { return 0 }
        if phase >= fallEnd {
            let settle = Ease.ramp(phase, fallEnd, fallEnd + 0.10)
            return maxAngle + sin(settle * .pi) * (2.5 * .pi / 180)
        }
        return maxAngle * Ease.fall(Ease.ramp(phase, fallStart, fallEnd))
    }

    private func drawBooks(
        in context: inout GraphicsContext,
        left: Double, top: Double, caseWidth: Double, caseHeight: Double,
        pivot: P, floorY: Double, bedHeight: Double, w: Double, h: Double
    ) {
        let bookWidth = caseWidth * 0.24
        let bookHeight = caseHeight * 0.11

        for index in 0..<3 {
            let shelfY = top + caseHeight * Double(index + 1) / 4
            let attached = P(left + caseWidth * (0.12 + Double(index) * 0.22) + bookWidth / 2,
                             shelfY - bookHeight / 2)

            let centre: P
            let spin: Double

            if phase < Self.detach {
                centre = attached.rotated(about: pivot, by: Self.angle(at: phase))
                spin = Self.angle(at: phase)
            } else {
                // Released. Position at the moment of release, then ballistic.
                let released = attached.rotated(about: pivot, by: Self.angle(at: Self.detach))
                let t = (phase - Self.detach) * 3.2
                let vx = w * (0.22 + Double(index) * 0.05)
                let vy = -h * 0.10
                let landing = floorY - bedHeight - bookHeight / 2
                centre = P(released.x + vx * t,
                           min(landing, released.y + vy * t + 0.9 * h * t * t))
                spin = Self.angle(at: Self.detach) + t * 2.1
            }

            let quad = Path.quad(
                P(centre.x - bookWidth / 2, centre.y - bookHeight / 2).rotated(about: centre, by: spin),
                P(centre.x + bookWidth / 2, centre.y - bookHeight / 2).rotated(about: centre, by: spin),
                P(centre.x + bookWidth / 2, centre.y + bookHeight / 2).rotated(about: centre, by: spin),
                P(centre.x - bookWidth / 2, centre.y + bookHeight / 2).rotated(about: centre, by: spin))

            let tint = index == 1 ? LedgeColor.accent : LedgeColor.primarySoft
            context.fill(quad, with: .color(tint.opacity(0.85)))
        }
    }
}

// MARK: - Hero 3 — the anchor bracket

/// An exploded L-bracket: the wall, the bookcase, the bracket and two screws
/// separate, hold apart long enough to read, then come together and lock.
///
/// It is the same hardware the fix-it plan specifies — a stud-mounted L-bracket
/// with two lag screws — so the picture is a promise the app keeps.
struct AnchorBracketHero: View {

    let phase: Double

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            let veil = Ease.loopVeil(phase, headEnd: 0.04, tailStart: 0.96)
            guard veil > 0.001, size.width > 0, size.height > 0 else { return }
            context.opacity = veil

            // Same fixed-aspect stage as the toppling hero, for the same reason.
            let width = Double(size.width)
            let height = Double(size.height)
            let stageWidth = min(width * 1.02, height * 1.60)
            let stageHeight = stageWidth / 1.60
            context.translateBy(x: (width - stageWidth) / 2,
                                y: (height - stageHeight) / 2)
            draw(in: &context, width: stageWidth, height: stageHeight)
        }
    }

    private func draw(in context: inout GraphicsContext, width w: Double, height h: Double) {

        // 0 = assembled, 1 = fully exploded.
        let separation = Ease.smooth(phase, 0.03, 0.30) - Ease.smooth(phase, 0.54, 0.82)
        let assembled = 1 - separation

        let wallX = w * 0.24
        let floorY = h * 0.90
        let caseTop = h * 0.20
        let caseLeft = wallX + w * 0.015 + separation * w * 0.10
        let caseRight = caseLeft + w * 0.36

        // ── Wall ────────────────────────────────────────────────────────
        let wall = Path(CGRect(x: wallX - w * 0.055, y: h * 0.05,
                               width: w * 0.055, height: floorY - h * 0.05))
        context.fill(wall, with: .color(LedgeColor.primary.opacity(0.28)))
        context.stroke(wall, with: .color(LedgeColor.primarySoft.opacity(0.7)), lineWidth: 1.25)

        var hatch = Path()
        var y = h * 0.09
        while y < floorY {
            hatch.move(to: P(wallX - w * 0.055, y).cg)
            hatch.addLine(to: P(wallX, y - h * 0.02).cg)
            y += h * 0.055
        }
        context.stroke(hatch, with: .color(LedgeColor.primarySoft.opacity(0.26)), lineWidth: 1)

        // ── Floor ───────────────────────────────────────────────────────
        var floor = Path()
        floor.move(to: P(0, floorY).cg)
        floor.addLine(to: P(w, floorY).cg)
        context.stroke(floor, with: .color(LedgeColor.primarySoft.opacity(0.45)), lineWidth: 1.5)

        // ── Bookcase ────────────────────────────────────────────────────
        let carcass = Path(CGRect(x: caseLeft, y: caseTop,
                                  width: caseRight - caseLeft, height: floorY - caseTop))
        context.fill(carcass, with: .color(LedgeColor.primary.opacity(0.30)))
        context.stroke(carcass, with: .color(LedgeColor.primarySoft.opacity(0.85)), lineWidth: 1.5)

        var shelves = Path()
        for index in 1...3 {
            let shelfY = caseTop + (floorY - caseTop) * Double(index) / 4
            shelves.move(to: P(caseLeft, shelfY).cg)
            shelves.addLine(to: P(caseRight, shelfY).cg)
        }
        context.stroke(shelves, with: .color(LedgeColor.primarySoft.opacity(0.45)), lineWidth: 1)

        // ── The L-bracket ───────────────────────────────────────────────
        let armLength = w * 0.11
        let thickness = max(4.0, h * 0.030)
        let corner = P(caseLeft + separation * w * 0.14,
                       caseTop + h * 0.04 - separation * h * 0.14)

        var bracket = Path()
        bracket.move(to: P(corner.x - armLength, corner.y).cg)
        bracket.addLine(to: corner.cg)
        bracket.addLine(to: P(corner.x, corner.y + armLength).cg)
        context.stroke(bracket,
                       with: .color(LedgeColor.accent),
                       style: StrokeStyle(lineWidth: thickness, lineCap: .round, lineJoin: .round))

        // ── Screws, with their alignment lines ──────────────────────────
        let screwRadius = max(2.5, h * 0.014)
        let seats = [P(corner.x - armLength * 0.55, corner.y),
                     P(corner.x, corner.y + armLength * 0.62)]
        let offsets = [P(0, -h * 0.24), P(w * 0.20, 0)]

        for (seat, offset) in zip(seats, offsets) {
            let position = P(seat.x + offset.x * separation, seat.y + offset.y * separation)
            if separation > 0.04 {
                var guideLine = Path()
                guideLine.move(to: position.cg)
                guideLine.addLine(to: seat.cg)
                context.stroke(guideLine,
                               with: .color(LedgeColor.primarySoft.opacity(0.42 * separation)),
                               style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }
            let head = Path(ellipseIn: CGRect(x: position.x - screwRadius,
                                              y: position.y - screwRadius,
                                              width: screwRadius * 2,
                                              height: screwRadius * 2))
            context.fill(head, with: .color(LedgeColor.primarySoft))
        }

        // ── The lock-in tick ────────────────────────────────────────────
        let secured = Ease.out(Ease.ramp(phase, 0.84, 0.94)) * assembled
        if secured > 0.01 {
            let centre = P(caseRight + w * 0.09, caseTop + h * 0.05)
            let radius = w * 0.05 * secured
            let disc = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius,
                                              width: radius * 2, height: radius * 2))
            context.fill(disc, with: .color(LedgeColor.accent.opacity(0.92)))
            var tick = Path()
            tick.move(to: P(centre.x - radius * 0.42, centre.y).cg)
            tick.addLine(to: P(centre.x - radius * 0.08, centre.y + radius * 0.34).cg)
            tick.addLine(to: P(centre.x + radius * 0.44, centre.y - radius * 0.36).cg)
            context.stroke(tick,
                           with: .color(LedgeColor.ink),
                           style: StrokeStyle(lineWidth: max(1.5, radius * 0.20),
                                              lineCap: .round, lineJoin: .round))
        }
    }
}

// MARK: - Previews

#Preview("Hero — room assembly") {
    ZStack {
        LedgeColor.ink.ignoresSafeArea()
        LoopingIllustration(duration: OnboardingPage.scan.heroDuration,
                            restPhase: OnboardingPage.scan.heroRestPhase) { phase in
            RoomAssemblyHero(phase: phase)
        }
        .frame(height: 380)
    }
}

#Preview("Hero — toppling") {
    ZStack {
        LedgeColor.ink.ignoresSafeArea()
        LoopingIllustration(duration: OnboardingPage.shake.heroDuration,
                            restPhase: OnboardingPage.shake.heroRestPhase) { phase in
            TopplingHero(phase: phase)
        }
        .frame(height: 380)
    }
}

#Preview("Hero — anchor bracket") {
    ZStack {
        LedgeColor.ink.ignoresSafeArea()
        LoopingIllustration(duration: OnboardingPage.fix.heroDuration,
                            restPhase: OnboardingPage.fix.heroRestPhase) { phase in
            AnchorBracketHero(phase: phase)
        }
        .frame(height: 380)
    }
}

#Preview("Heroes — reduce motion (rest frames)") {
    ZStack {
        LedgeColor.ink.ignoresSafeArea()
        VStack(spacing: 0) {
            RoomAssemblyHero(phase: OnboardingPage.scan.heroRestPhase)
            TopplingHero(phase: OnboardingPage.shake.heroRestPhase)
            AnchorBracketHero(phase: OnboardingPage.fix.heroRestPhase)
        }
    }
}
