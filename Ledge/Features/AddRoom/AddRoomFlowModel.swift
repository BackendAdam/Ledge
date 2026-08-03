//
//  AddRoomFlowModel.swift
//  Ledge — Add Room
//
//  The spine of the consumer path:
//
//      name it  →  film it  →  build it  →  stand in it  →  shake it  →  read it
//
//  One object owns the whole sequence, for two reasons.
//
//  1. **The room has to start building before anyone asks for it.** Assembling the
//     apartment — meshes, PBR textures, the synthesised IBL — takes seconds. If the build
//     started when the reconstruction screen appeared, the reconstruction screen would be a
//     stall with a progress bar drawn on it. So the build is kicked off the moment the
//     camera opens, runs underneath the capture, and is normally finished before the user
//     has stopped filming. That scheduling decision belongs to whoever knows both steps
//     exist, which is this object and nothing else.
//
//  2. **The 3D room is expensive and must exist exactly once.** `DemoRoomModel` already
//     owns the scene lifecycle, the camera pose, the quake and the breakage system, and it
//     is the thing `DemoExplorerView` and `DemoRealityView` are written against. So this
//     model *holds* one and delegates to it rather than reimplementing any of it. Every
//     scene-side effect here is a one-line call into `demo`.
//
//  The step machine and `DemoRoomModel.Phase` are deliberately not the same enum. This one
//  is about where the user is in the product; that one is about what the renderer is doing.
//  They meet in exactly one place — `noteDemoPhase(_:)` — so the quake, which is driven
//  entirely by `DemoExplorerView` and the per-frame tick, can move this model without this
//  model having to poll anything.
//

import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class AddRoomFlowModel {

    /// Where the user is. Ordered as they are reached.
    enum Step: Equatable {
        /// Naming the room. The only step with no room and no camera.
        case naming
        /// The guided panorama capture, live or replaced by the bundled walkthrough.
        case capturing
        /// The reconstruction.
        case processing
        /// Standing in the finished room.
        case exploring
        /// The earthquake is running.
        case shaking
        /// The structured report.
        case analysis

        /// True for the steps that own the whole display, so the shell's tab bar stands
        /// down.
        ///
        /// The analysis is immersive too, and that is a correction rather than a
        /// preference. It reads like a document and it would have been reasonable to leave
        /// the tab bar under it — except that the report is *layered over* the still-live
        /// explorer, whose 3D viewport deliberately ignores the safe area. The layer they
        /// share therefore reaches under the tab bar, and the report's docked
        /// "Back to the room" button came out half-hidden behind it. Standing the tab bar
        /// down is the honest fix: this flow owns the display from the moment the camera
        /// opens until the user leaves, and the report's own button is the way out.
        var isImmersive: Bool {
            switch self {
            case .capturing, .processing, .exploring, .shaking, .analysis: return true
            case .naming: return false
            }
        }

        /// Stable machine name, for the launch arguments and for tests.
        var name: String {
            switch self {
            case .naming: return "naming"
            case .capturing: return "capturing"
            case .processing: return "processing"
            case .exploring: return "exploring"
            case .shaking: return "shaking"
            case .analysis: return "analysis"
            }
        }
    }

    private(set) var step: Step = .naming

    /// What the user typed. Never forced: an empty name falls back to `defaultRoomName`
    /// everywhere it is displayed, so nobody is blocked by a text field.
    var roomName: String = ""

    /// The photoreal apartment, its quake and its scene lifecycle, reused wholesale.
    let demo = DemoRoomModel()

    /// True when the user replaced the live camera with the bundled walkthrough.
    ///
    /// Recorded rather than hidden. It is what makes the demo honest on stage — and the
    /// only reason the finished room is an apartment in Bristol Street rather than
    /// whatever the phone was actually pointed at.
    var usedDemoInjection = false

    /// The library id of the room this flow wrote, once it has written one.
    ///
    /// The flow used to end without saving anything, which was survivable right up until
    /// the moment the user went back to the Rooms tab and read the seeded sample that
    /// happened to share their room's name as proof that it had saved. Now the room is
    /// written the moment it exists, and this id is how the flow knows not to write it
    /// twice — the user can walk out to Rooms and back mid-flow, and the shell keeps this
    /// object alive across that.
    private(set) var savedRoomID: UUID?

    init() {}

    // MARK: - Names

    /// Shown wherever the room is named, so a user who skipped the field still gets a
    /// sentence rather than a blank.
    static let defaultRoomName = "Living room"

    /// The one-tap suggestions on the naming screen. Four, because a fifth turns a shortcut
    /// into a menu.
    static let suggestedNames = ["Living room", "Bedroom", "Kitchen", "Office"]

    var trimmedName: String {
        roomName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var displayName: String {
        trimmedName.isEmpty ? Self.defaultRoomName : trimmedName
    }

    /// Whether the naming screen's primary action is live.
    var canBeginCapture: Bool { !trimmedName.isEmpty }

    // MARK: - Flow

    /// naming → capturing.
    ///
    /// Also starts the room building. This is the whole reason the reconstruction screen
    /// can be a ten-second animation rather than a ten-second wait: by the time the user
    /// gets there the work is usually already done, and when it is not, the screen holds
    /// honestly until it is.
    func beginCapture() {
        guard step == .naming else { return }
        step = .capturing
        Task { await demo.prepareScene() }
    }

    /// capturing → processing.
    ///
    /// `demo` is moved into its generating phase here rather than at the end of the
    /// reconstruction, because `DemoRoomModel.finishGenerating()` will only accept the
    /// transition from that phase — the same guard the scripted demo relies on.
    func finishCapture(injected: Bool) {
        guard step == .capturing else { return }
        usedDemoInjection = injected
        demo.confirmScan()
        step = .processing
    }

    /// processing → exploring. The room exists by now; this hands it to the explorer.
    func finishProcessing() {
        guard step == .processing else { return }
        demo.finishGenerating()
        step = .exploring
    }

    /// The quake is started and stopped by `DemoExplorerView`, so the only way this model
    /// learns about it is by being told. Called from the view's `onChange`.
    func noteDemoPhase(_ phase: DemoRoomModel.Phase) {
        switch phase {
        case .shaking:
            if step == .exploring { step = .shaking }
        case .exploring, .results:
            if step == .shaking { step = .exploring }
        case .intro, .reviewing, .generating:
            break
        }
    }

    /// → analysis. Reachable from the room and from the results sheet.
    func showAnalysis() {
        guard step == .exploring || step == .shaking else { return }
        step = .analysis
    }

    /// analysis → exploring. The room is still standing exactly as the quake left it,
    /// because nothing was torn down to show a report.
    func backToRoom() {
        guard step == .analysis else { return }
        step = .exploring
    }

    // MARK: - Saving

    /// Writes the reconstructed room to the library, once.
    ///
    /// Called when the room first appears rather than when the user leaves, for two
    /// reasons: leaving is the one moment a user may do by killing the app, and a room that
    /// exists on screen but not on disk is a room the product has quietly lost. The
    /// conversion itself lives in `AddRoomExport`.
    ///
    /// Failure is deliberately quiet. Nothing on this screen depends on the write having
    /// happened — the room, the earthquake and the report are all in memory — so a full
    /// disk should not interrupt someone standing in their own living room.
    func saveRoomIfNeeded(to store: RoomStore) async {
        guard savedRoomID == nil, demo.isSceneReady else { return }
        let room = AddRoomExport.room(named: displayName, from: demo.scene)
        do {
            let saved = try await store.save(room)
            savedRoomID = saved.id
        } catch {
            #if DEBUG
            print("[AddRoomFlowModel] could not save \(room.name): \(error)")
            #endif
        }
    }

    /// Back to the beginning, with the room released.
    ///
    /// Deliberately destructive: the scene holds hundreds of megabytes of GPU resources, so
    /// "start over" that quietly kept the old apartment alive would cost a second room's
    /// worth of memory the moment the next capture began.
    func startOver() {
        demo.teardown()
        usedDemoInjection = false
        roomName = ""
        // The room that was saved stays in the library — starting over means scanning the
        // next room, not undoing the last one.
        savedRoomID = nil
        step = .naming
    }

    // MARK: - Launch arguments

    /// `-ledgeAddRoomStep <step>` drops straight into any step of the flow.
    ///
    /// Debug-only, and the same shape as `DemoRoomModel.applyLaunchOverride()`: the screen
    /// asks once, on appear, and the model decides. It exists because the deeper steps take
    /// a camera, a ten-second reconstruction and an earthquake to reach by hand, which no
    /// screenshot sweep or verification pass should have to sit through.
    ///
    /// - Returns: true if an override was applied, so the caller can skip its own setup.
    @discardableResult
    func applyLaunchOverride(_ arguments: LaunchArguments = LaunchArguments()) async -> Bool {
        #if DEBUG
        guard let target = arguments.addRoomStep else { return false }

        if roomName.isEmpty { roomName = Self.defaultRoomName }

        switch target {
        case "naming":
            step = .naming
            return true
        case "capturing":
            beginCapture()
            return true
        case "processing":
            beginCapture()
            finishCapture(injected: true)
            return true
        // `shaking` is not offered: the quake is owned by the explorer's controls, and a
        // flag that landed in the room without shaking would be a lie. Use the demo flow's
        // `-ledgeDemoPhase shake` to see a running quake.
        case "exploring", "analysis":
            beginCapture()
            finishCapture(injected: true)
            await demo.prepareScene()
            finishProcessing()

            // The report is a report *of an earthquake*, so jumping to it has to run one.
            // Landing on "the earthquake has not run yet" would make this argument useless
            // for the one screen it is most needed on — every number, finding and score
            // below the header is derived from measured displacement, and none of it
            // exists until the room has actually been shaken.
            //
            // The quake is stepped by the explorer's per-frame tick, which only turns over
            // once the `RealityView` is mounted, so this waits on the quake's own state
            // rather than on a clock. The cap is a safety net: if the scene never mounts,
            // the report opens empty rather than hanging here forever.
            if target == "analysis" {
                demo.startQuake(intensity: .viii)
                let deadline = Date().addingTimeInterval(45)
                while demo.quake.state != .finished, Date() < deadline {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    if Task.isCancelled { return true }
                }
                showAnalysis()
            }
            return true
        default:
            return false
        }
        #else
        return false
        #endif
    }
}
