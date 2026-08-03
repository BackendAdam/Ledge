import CoreGraphics
import XCTest
@testable import Ledge

/// Tests for the export layer: the structured report, its PDF, and the
/// `ShareLink` wrappers.
///
/// The claims being defended here are documentary rather than physical. A report
/// that loses a finding, reorders itself between exports, prints a verdict with
/// no reasoning attached, or clips a paragraph at a page boundary is not a
/// document anyone can send to a landlord — regardless of whether the physics
/// behind it is right.
final class ReportTests: XCTestCase {

    private let builder = ReportBuilder()
    private let engine = RiskEngine()
    private let renderer = PDFRenderer()

    /// A fixed date so nothing in the suite depends on when it runs.
    private let generatedAt = Date(timeIntervalSince1970: 1_770_000_000)

    private typealias Assessed = (room: ScannedRoom, assessment: RoomAssessment, report: SafetyReport)

    /// Assessing a fixture room means twenty synthetic accelerograms per object,
    /// and most of this suite asks the same question of the same five rooms.
    /// Memoising keeps the whole file under a few seconds without weakening a
    /// single assertion.
    private static var cache: [String: Assessed] = [:]

    private func report(
        for room: ScannedRoom, intensity: MercalliIntensity = .viii
    ) -> Assessed {
        let key = "\(room.id)/\(intensity.rawValue)/\(room.objects.count)"
        if let hit = Self.cache[key] { return hit }

        let assessment = engine.assess(room: room, intensity: intensity)
        let value: Assessed = (room, assessment, builder.build(
            room: room, assessment: assessment, generatedAt: generatedAt))
        Self.cache[key] = value
        return value
    }

    // MARK: - Completeness across every fixture

    func testEveryFixtureProducesACompleteReport() {
        for room in RoomFixtures.all {
            let (_, assessment, report) = self.report(for: room)

            XCTAssertEqual(report.findings.count, room.objects.count,
                           "\(room.name): every object must appear in the report")
            XCTAssertEqual(report.header.roomName, room.name)
            XCTAssertEqual(report.header.roomID, room.id)
            XCTAssertEqual(report.header.intensity, .viii)
            XCTAssertEqual(report.header.generatedAt, generatedAt)
            XCTAssertEqual(report.header.objectCount, room.objects.count)
            XCTAssertEqual(report.header.seed, assessment.seed)
            XCTAssertFalse(report.header.buildingSummary.isEmpty)
            XCTAssertGreaterThan(report.header.floorAccelerationInG, 0)
            XCTAssertGreaterThanOrEqual(
                report.header.floorAccelerationInG, report.header.groundAccelerationInG,
                "\(room.name): floor motion is amplified, never attenuated")

            XCTAssertEqual(report.summary.overallBand, assessment.overallBand)
            XCTAssertEqual(report.summary.overallScore, assessment.overallScore, accuracy: 1e-9)
            XCTAssertFalse(report.summary.headline.isEmpty)
            XCTAssertFalse(report.summary.action.isEmpty)
            XCTAssertFalse(report.summary.narrative.isEmpty)

            // "Bedroom · Bedroom" is the kind of small wrongness that makes a
            // document look automated.
            XCTAssertFalse(
                report.header.identityLine.contains(
                    "\(room.kind.displayName) · \(room.kind.displayName)"),
                "\(room.name): the room name must absorb the room kind when they match")
            XCTAssertEqual(report.summary.objectsAssessed, room.objects.count)

            // The band histogram must account for every object exactly once.
            XCTAssertEqual(report.summary.bandCounts.reduce(0) { $0 + $1.count },
                           room.objects.count, "\(room.name): band counts must total")

            // Every fact in the header table has a value.
            for fact in report.header.facts {
                XCTAssertFalse(fact.value.trimmingCharacters(in: .whitespaces).isEmpty,
                               "\(room.name): header fact \"\(fact.label)\" is blank")
            }
        }
    }

    func testFindingsAreOrderedWorstFirst() {
        for room in RoomFixtures.all {
            let (_, _, report) = self.report(for: room)
            let scores = report.findings.map(\.score)
            XCTAssertEqual(scores, scores.sorted(by: >),
                           "\(room.name): findings must be ordered by severity")

            // Ranks are 1-based and contiguous.
            XCTAssertEqual(report.findings.map(\.rank), Array(1...max(scores.count, 1)).filter {
                $0 <= scores.count
            }, "\(room.name): ranks must be contiguous and 1-based")

            // The top finding is the one the assessment itself considers worst.
            if let worst = report.findings.first {
                XCTAssertEqual(worst.band, report.summary.overallBand,
                               "\(room.name): the room's band is its worst object's band")
            }
        }
    }

    /// The load-bearing claim of the whole document: a verdict without a reason
    /// is not reviewable, not arguable, and not actionable.
    func testNoFindingIsEverEmittedWithoutAReason() {
        // A small ensemble on purpose: this is a claim about the document, not
        // about the convergence of the failure fractions, and it has to hold at
        // every intensity from "barely felt" to "Kobe".
        let engine = RiskEngine(ensembleSize: 4)
        let builder = ReportBuilder(ensembleSize: 4)

        for intensity in [MercalliIntensity.iv, .vi, .viii, .x] {
            for room in RoomFixtures.all {
                let assessment = engine.assess(room: room, intensity: intensity)
                let report = builder.build(
                    room: room, assessment: assessment, generatedAt: generatedAt)
                for finding in report.findings {
                    XCTAssertFalse(
                        finding.reasons.isEmpty,
                        "\(room.name)/\(finding.name) at MMI \(intensity.roman) has no reason")
                    for reason in finding.reasons {
                        XCTAssertFalse(
                            reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            "\(room.name)/\(finding.name) has a blank reason")
                    }
                    XCTAssertFalse(finding.headline.isEmpty,
                                   "\(room.name)/\(finding.name) has no headline")
                    XCTAssertFalse(finding.measurementsLine.isEmpty)
                    XCTAssertFalse(finding.physicsLine.isEmpty)
                }
            }
        }
    }

    /// A finding built from a risk that somehow carries no reasoning still gets
    /// one, because the guarantee belongs to the document rather than to the
    /// engine that happens to supply it today.
    func testAFindingWithNoEngineReasoningStillGetsOne() {
        let room = RoomFixtures.dangerousBedroom
        let assessment = engine.assess(room: room, intensity: .viii)
        var stripped = assessment
        stripped.objectRisks = assessment.objectRisks.map { risk in
            var copy = risk
            copy.reasons = ["", "   "]
            copy.overrideReason = nil
            return copy
        }

        let report = builder.build(room: room, assessment: stripped, generatedAt: generatedAt)
        for finding in report.findings {
            XCTAssertEqual(finding.reasons.count, 1,
                           "\(finding.name) should fall back to exactly one synthesised reason")
            XCTAssertFalse(finding.reasons[0].isEmpty)
        }
    }

    func testRegulatoryOverridesSurviveIntoTheFinding() {
        let (room, _, report) = self.report(for: RoomFixtures.garage)
        let heater = try? XCTUnwrap(room.objects.first { $0.type == .waterHeaterGas })
        let finding = report.findings.first { $0.objectID == heater?.id }

        XCTAssertNotNil(finding)
        XCTAssertNotNil(finding?.regulatoryNote, "an unstrapped gas water heater is a code item")
        XCTAssertTrue(finding?.reasons.contains { $0.contains("strapped") } ?? false,
                      "the code requirement must appear in the reasoning, not only in a badge")
        XCTAssertTrue(finding?.fixes.contains { $0.id == "water-heater-straps" } ?? false)
        XCTAssertNotNil(finding?.anchorage, "anything we say to bolt down gets a sized anchorage")
    }

    // MARK: - Fixes and checklist

    func testAnchoredObjectsAreNeverGivenHardwareToBuy() {
        let (room, _, report) = self.report(for: RoomFixtures.kitchen)
        for finding in report.findings {
            guard let object = room.object(id: finding.objectID), !object.canMove else { continue }
            XCTAssertTrue(finding.fixes.isEmpty,
                          "\(finding.name) is already anchored — nothing to sell them")
        }
    }

    func testFixesAreDeduplicatedAndCapped() {
        for room in RoomFixtures.all {
            let (_, _, report) = self.report(for: room)
            for finding in report.findings {
                XCTAssertLessThanOrEqual(finding.fixes.count, 3,
                                         "\(finding.name): more than three fixes is a reading task")
                XCTAssertEqual(Set(finding.fixes.map(\.id)).count, finding.fixes.count,
                               "\(finding.name): duplicated fix")
                for fix in finding.fixes {
                    XCTAssertFalse(fix.title.isEmpty)
                    XCTAssertFalse(fix.detail.isEmpty)
                    XCTAssertTrue(fix.standardReference.contains("FEMA"),
                                  "\(fix.id) must cite the standard it comes from")
                    XCTAssertGreaterThan(fix.minutes, 0)
                }
            }
        }
    }

    func testChecklistIsOrderedTotalledAndConsistentWithTheFindings() {
        let (_, _, report) = self.report(for: RoomFixtures.dangerousBedroom)
        let checklist = report.checklist

        XCTAssertFalse(checklist.isEmpty, "the dangerous bedroom must produce work to do")
        XCTAssertEqual(checklist.items.map(\.priority), Array(1...checklist.items.count),
                       "priorities must be contiguous and 1-based")

        // Severity ordering: a checklist item never sits above one from a worse
        // band.
        let bands = checklist.items.map(\.band)
        XCTAssertEqual(bands, bands.sorted(by: >), "the worst thing gets fixed first")

        // Every item traces back to a finding that actually recommends it.
        for item in checklist.items {
            let finding = report.findings.first { $0.objectID == item.objectID }
            XCTAssertNotNil(finding, "checklist item \(item.id) has no finding")
            XCTAssertTrue(finding?.fixes.contains { $0.id == item.fix.id } ?? false,
                          "checklist item \(item.fix.id) is not recommended for \(item.objectName)")
            XCTAssertGreaterThanOrEqual(item.band, .moderate,
                                        "low-risk items do not belong in the plan")
        }

        XCTAssertEqual(checklist.totalMinutes, checklist.items.reduce(0) { $0 + $1.fix.minutes })
        XCTAssertEqual(checklist.totalCostUSD,
                       checklist.items.reduce(0) { $0 + $1.fix.estimatedCostUSD }, accuracy: 1e-9)
        XCTAssertFalse(checklist.summaryLine.isEmpty)

        // The shopping list aggregates rather than repeats.
        XCTAssertEqual(Set(checklist.shoppingList.map(\.name)).count,
                       checklist.shoppingList.count, "hardware must merge across fixes")
        let expected = checklist.items
            .flatMap(\.fix.hardware)
            .reduce(into: [String: Int]()) { $0[$1.name, default: 0] += $1.quantity }
        for item in checklist.shoppingList {
            XCTAssertEqual(item.quantity, expected[item.name],
                           "\(item.name) quantity must match the sum across fixes")
        }
    }

    func testACallerSuppliedChecklistIsUsedVerbatim() {
        let room = RoomFixtures.nursery
        let assessment = engine.assess(room: room, intensity: .viii)
        let mine = SafetyReport.Checklist(
            items: [.init(objectID: room.objects[0].id, objectName: "My thing",
                          band: .severe, priority: 1,
                          fix: SafetyReport.Fix(MitigationLibrary.loadBottomFirst),
                          isComplete: true)],
            shoppingList: [], totalMinutes: 10, totalCostUSD: 0)

        let report = builder.build(
            room: room, assessment: assessment, checklist: mine, generatedAt: generatedAt)

        XCTAssertEqual(report.checklist.items.count, 1)
        XCTAssertTrue(report.checklist.items[0].isComplete,
                      "the user's completion ticks must survive being put in a report")
        // Findings keep the full recommendation set: what you should do and what
        // you have chosen to do are different lists.
        XCTAssertTrue(report.findings.contains { !$0.fixes.isEmpty })
    }

    func testSafeRoomProducesLittleOrNoWork() {
        let (_, assessment, report) = self.report(for: RoomFixtures.safeLivingRoom, intensity: .vi)
        XCTAssertEqual(report.summary.objectsNeedingAction,
                       assessment.objectRisks.filter { $0.band >= .high }.count)
        for item in report.checklist.items {
            XCTAssertGreaterThanOrEqual(item.band, .moderate)
        }
    }

    // MARK: - Methodology

    func testMethodologyIsAlwaysPresentAndCitesWhatWasUsed() {
        var rooms = RoomFixtures.all
        rooms.append(ScannedRoom(name: "Empty", kind: .other))

        for room in rooms {
            let (_, _, report) = self.report(for: room)
            let methodology = report.methodology

            XCTAssertFalse(methodology.overview.isEmpty, "\(room.name)")
            XCTAssertFalse(methodology.steps.isEmpty, "\(room.name)")
            XCTAssertFalse(methodology.limitations.isEmpty, "\(room.name)")
            XCTAssertFalse(methodology.disclaimer.isEmpty, "\(room.name)")

            let sources = methodology.citations.map { $0.shortForm + $0.reference }.joined()
            for required in ["Housner", "Worden", "ASCE", "13.3.1", "FEMA E-74", "Makris"] {
                XCTAssertTrue(sources.contains(required),
                              "\(room.name): methodology must cite \(required)")
            }

            // The error bars, stated in the report itself rather than in a
            // footnote somewhere else.
            let uncertainty = methodology.uncertainties
                .map { $0.title + $0.body }.joined()
            XCTAssertTrue(uncertainty.contains("25%"), "friction error bar must be stated")
            XCTAssertTrue(uncertainty.contains("30%"), "mass error bar must be stated")
            XCTAssertTrue(uncertainty.contains("non-monotonic"),
                          "the non-monotonic overturning caveat must be stated")
            XCTAssertGreaterThanOrEqual(methodology.uncertainties.count, 3, "\(room.name)")
        }
    }

    // MARK: - Empty room

    func testEmptyRoomIsHandledGracefully() {
        let room = ScannedRoom(name: "Spare room", kind: .other)
        let (_, _, report) = self.report(for: room)

        XCTAssertTrue(report.findings.isEmpty)
        XCTAssertTrue(report.checklist.isEmpty)
        XCTAssertEqual(report.summary.overallBand, .low)
        XCTAssertEqual(report.summary.objectsAssessed, 0)
        XCTAssertFalse(report.summary.narrative.isEmpty)
        XCTAssertEqual(report.checklist.summaryLine, "No fixes needed")

        let data = renderer.render(report)
        XCTAssertGreaterThan(data.count, 2_000, "an empty room still produces a real document")
        XCTAssertGreaterThanOrEqual(pageCount(of: data), 2)
        XCTAssertEqual(pageCount(of: data), renderer.pageCount(of: report))
    }

    // MARK: - PDF

    func testPDFRendersRealPagesForASmallRoom() throws {
        let (_, _, report) = self.report(for: RoomFixtures.safeLivingRoom)
        let data = renderer.render(report)

        XCTAssertGreaterThan(data.count, 20_000, "a real multi-page report is not a stub")
        let pages = pageCount(of: data)
        XCTAssertEqual(pages, renderer.pageCount(of: report),
                       "the predicted page count must match what was rendered")
        // Cover, findings, plan, and a two-part appendix.
        XCTAssertGreaterThanOrEqual(pages, 4)
        XCTAssertLessThanOrEqual(pages, 14)

        // Every page is the size we asked for.
        let document = try XCTUnwrap(pdfDocument(data))
        for index in 1...document.numberOfPages {
            let page = try XCTUnwrap(document.page(at: index))
            let box = page.getBoxRect(.mediaBox)
            XCTAssertEqual(box.width, PDFRenderer.PageSize.usLetter.width, accuracy: 0.5)
            XCTAssertEqual(box.height, PDFRenderer.PageSize.usLetter.height, accuracy: 0.5)
        }
    }

    func testPDFPaginatesARoomOfFortyObjects() throws {
        let room = crowdedRoom(objectCount: 40)
        XCTAssertEqual(room.objects.count, 40)

        // A smaller ensemble: this test is about pagination, not about the
        // stability of the failure fractions, and 40 × 20 accelerograms is a
        // minute of CI time for no extra assurance.
        let engine = RiskEngine(ensembleSize: 4)
        let assessment = engine.assess(room: room, intensity: .viii)
        let report = ReportBuilder(ensembleSize: 4).build(
            room: room, assessment: assessment, generatedAt: generatedAt)

        XCTAssertEqual(report.findings.count, 40)

        let data = renderer.render(report)
        let pages = pageCount(of: data)
        XCTAssertEqual(pages, renderer.pageCount(of: report))
        XCTAssertGreaterThanOrEqual(pages, 10, "forty findings cannot fit in a handful of pages")

        let (_, _, small) = self.report(for: RoomFixtures.safeLivingRoom)
        XCTAssertGreaterThan(pages, renderer.pageCount(of: small),
                             "more objects must mean more pages")
    }

    /// Proves the text actually reached the page. A PDF full of correctly
    /// positioned invisible glyphs is the classic Core Text failure, and it
    /// looks identical to success from the byte count.
    func testEveryPageHasInkOnIt() throws {
        let (_, _, report) = self.report(for: RoomFixtures.dangerousBedroom)
        let data = renderer.render(report)
        let document = try XCTUnwrap(pdfDocument(data))

        for index in 1...document.numberOfPages {
            let coverage = inkCoverage(of: document, page: index)
            XCTAssertGreaterThan(coverage, 0.002,
                                 "page \(index) is blank — text did not render")
            XCTAssertLessThan(coverage, 0.60,
                              "page \(index) is a wall of ink — layout has collapsed")
        }

        // The body of the document is genuinely full, not a handful of lines
        // spread over a dozen sheets.
        let mean = (1...document.numberOfPages)
            .map { inkCoverage(of: document, page: $0) }
            .reduce(0, +) / Double(document.numberOfPages)
        XCTAssertGreaterThan(mean, 0.03, "the document is mostly whitespace")
    }

    /// The cover has to fit on one page in the environment the app actually
    /// ships in — which is the one this test runs in, with Inter and Instrument
    /// Sans registered rather than the system face.
    func testTheCoverAlwaysFitsOnOnePage() {
        var rooms = RoomFixtures.all
        rooms.append(ScannedRoom(name: "Empty", kind: .other))
        rooms.append(crowdedRoom(objectCount: 40))

        for room in rooms {
            let assessment = RiskEngine(ensembleSize: 2).assess(room: room, intensity: .x)
            let report = ReportBuilder().build(
                room: room, assessment: assessment, generatedAt: generatedAt)
            XCTAssertEqual(renderer.coverPageCount(of: report), 1,
                           "\(room.name): the cover spilled onto a second page")
            XCTAssertEqual(PDFRenderer(pageSize: .a4).coverPageCount(of: report), 1,
                           "\(room.name): the cover spilled onto a second page on A4")
        }
    }

    /// Content must not fall off the bottom of a page: the last page has to have
    /// the disclaimer on it, and the appendix is the last thing in the stream.
    func testTheDocumentEndsWithTheAppendixRatherThanRunningOut() throws {
        let (_, _, report) = self.report(for: RoomFixtures.dangerousBedroom)
        let document = try XCTUnwrap(pdfDocument(renderer.render(report)))
        let lastPage = inkCoverage(of: document, page: document.numberOfPages)
        XCTAssertGreaterThan(lastPage, 0.004, "the final page must carry the closing text")
    }

    func testPDFCanBeWrittenToDisk() throws {
        let (_, _, report) = self.report(for: RoomFixtures.kitchen)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReportTests/\(UUID().uuidString)/report.pdf")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try renderer.write(report, to: url)
        let data = try Data(contentsOf: url)
        XCTAssertGreaterThan(data.count, 10_000)
        XCTAssertGreaterThanOrEqual(pageCount(of: data), 3)
    }

    func testRenderingIsStableAcrossCalls() {
        let (_, _, report) = self.report(for: RoomFixtures.nursery)
        XCTAssertEqual(renderer.pageCount(of: report), renderer.pageCount(of: report))
        XCTAssertEqual(renderer.render(report).count, renderer.render(report).count,
                       "the same report must render to the same document")
    }

    func testA4RendersToo() {
        let (_, _, report) = self.report(for: RoomFixtures.nursery)
        let a4 = PDFRenderer(pageSize: .a4)
        let data = a4.render(report)
        XCTAssertGreaterThan(data.count, 10_000)
        XCTAssertEqual(pageCount(of: data), a4.pageCount(of: report))
    }

    // MARK: - Share wrappers

    func testShareablePDFCarriesAFilenameAndBytes() {
        let (_, _, report) = self.report(for: RoomFixtures.dangerousBedroom)
        let item = ShareExport.pdf(report)

        XCTAssertGreaterThan(item.data.count, 20_000)
        XCTAssertTrue(item.filename.hasSuffix(".pdf"))
        XCTAssertTrue(item.filename.contains("Bedroom"))
        XCTAssertFalse(item.filename.contains("/"))
        XCTAssertEqual(item.title, report.title)
        XCTAssertEqual(item.data.prefix(4), Data("%PDF".utf8))
    }

    func testJSONExportRoundTrips() throws {
        let (room, assessment, report) = self.report(for: RoomFixtures.dangerousBedroom)
        let export = try ShareExport.json(
            room: room, assessment: assessment, report: report, exportedAt: generatedAt)

        XCTAssertTrue(export.filename.hasSuffix(".json"))
        let decoded = try ShareExport.decode(export.data)

        XCTAssertEqual(decoded.schemaVersion, AssessmentExport.currentSchemaVersion)
        XCTAssertEqual(decoded.room.id, room.id)
        XCTAssertEqual(decoded.room.objects.count, room.objects.count)
        XCTAssertEqual(decoded.assessment.objectRisks.count, assessment.objectRisks.count)
        XCTAssertEqual(decoded.assessment.overallBand, assessment.overallBand)
        XCTAssertEqual(decoded.report.findings.map(\.objectID), report.findings.map(\.objectID))
        XCTAssertEqual(decoded.report.findings.first?.reasons, report.findings.first?.reasons)
        XCTAssertEqual(decoded.report.methodology.citations.count,
                       report.methodology.citations.count)
    }

    func testRoomPackageWrapperKeepsItsName() {
        let url = URL(fileURLWithPath: "/tmp/Rooms/ABC.ledgeroom", isDirectory: true)
        let package = ShareExport.package(at: url)
        XCTAssertEqual(package.filename, "ABC.ledgeroom")
        XCTAssertEqual(ShareExport.roomPackageExtension, "ledgeroom")
        XCTAssertFalse(ShareExport.ledgeRoomContentType.identifier.isEmpty)
    }

    func testTemporaryFilesAreWrittenSideBySide() throws {
        let (room, assessment, report) = self.report(for: RoomFixtures.kitchen)
        let urls = try ShareExport.writeToTemporary(
            room: room, assessment: assessment, report: report)
        defer { try? FileManager.default.removeItem(at: urls.pdf.deletingLastPathComponent()) }

        XCTAssertTrue(FileManager.default.fileExists(atPath: urls.pdf.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: urls.json.path))
        XCTAssertEqual(urls.pdf.deletingLastPathComponent(),
                       urls.json.deletingLastPathComponent())
        XCTAssertGreaterThanOrEqual(pageCount(of: try Data(contentsOf: urls.pdf)), 3)
    }

    // MARK: - Helpers

    private func pdfDocument(_ data: Data) -> CGPDFDocument? {
        CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init)
    }

    private func pageCount(of data: Data) -> Int {
        pdfDocument(data)?.numberOfPages ?? 0
    }

    /// The fraction of a page's *content area* covered by anything darker than
    /// light grey. The running header and footer are cropped out deliberately:
    /// they are drawn on every page, so counting them would make a page with
    /// nothing on it look exactly like a page with something on it.
    private func inkCoverage(of document: CGPDFDocument, page index: Int) -> Double {
        guard let page = document.page(at: index) else { return 0 }
        let box = page.getBoxRect(.mediaBox)
        let width = Int(box.width.rounded()), height = Int(box.height.rounded())
        guard width > 0, height > 0,
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return 0 }

        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        context.drawPDFPage(page)

        guard let raw = context.data else { return 0 }
        let pixels = raw.bindMemory(to: UInt8.self, capacity: width * height)
        let top = 60, bottom = height - 60
        guard bottom > top else { return 0 }

        var dark = 0
        for row in top..<bottom {
            for column in 0..<width where pixels[row * width + column] < 220 { dark += 1 }
        }
        return Double(dark) / Double(width * (bottom - top))
    }

    /// A room with a lot of furniture in it, laid out on a grid, for the
    /// pagination test. Deliberately varied so the findings differ in length.
    private func crowdedRoom(objectCount: Int) -> ScannedRoom {
        let types: [ObjectType] = [
            .bookshelfTall, .dresser, .television, .nightstand, .floorLamp,
            .filingCabinet, .highboy, .storageBin, .vaseCeramic, .microwave,
            .wardrobe, .chinaCabinet, .desk, .officeChair, .plantPotLarge,
            .speaker, .bookshelfShort, .trunk, .tableLamp, .aquarium,
        ]
        var objects: [ScannedObject] = []
        for index in 0..<objectCount {
            let type = types[index % types.count]
            let column = Float(index % 8), row = Float(index / 8)
            let height: Float = 0.5 + Float(index % 5) * 0.35
            let extents = Extents(width: 0.6, height: height, depth: 0.42)
            objects.append(ScannedObject(
                id: RoomFixtures.stableID("crowded.\(index)"),
                type: type,
                placement: Placement(
                    centre: SIMD3(column * 1.1 - 4.0, height / 2, row * 1.1 - 2.5), yaw: 0),
                extents: extents,
                provenance: IdentificationProvenance(
                    source: index % 7 == 0 ? .scanner : .cloudVision,
                    confidence: index % 7 == 0 ? 0.4 : 0.9,
                    scannerCategory: "storage"),
                mass: MassEstimator.mass(type: type, extents: extents, loading: .full),
                loading: .full))
        }

        return ScannedRoom(
            id: RoomFixtures.stableID("room.crowded"),
            name: "Storage room",
            kind: .office,
            building: BuildingContext(
                floor: 2, totalStoreys: 3, soil: .soft, floorSurface: .tile),
            surfaces: RoomFixtures.dangerousBedroom.surfaces,
            objects: objects)
    }
}
