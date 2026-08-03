//
//  AddRoomView.swift
//  Ledge — Add Room, the tab root
//
//  The whole consumer path lives at one tab root and switches on
//  `AddRoomFlowModel.Step`. It does not push.
//
//  That is a deliberate departure from the scan flow (S-07…S-12), which pushes and then
//  performs path surgery so nobody can swipe back into a torn-down camera. Here there is
//  nothing to swipe back to: every step replaces the last, the 3D room has to survive from
//  the moment it is built until the user leaves, and a `NavigationStack` that kept the
//  camera and the reconstruction alive underneath the room would hold a camera session and
//  a few hundred megabytes of textures for no reason. One root, one live step.
//
//  The tab bar stands down for the steps that own the display. It is told to, through
//  `Router.setTabRootImmersive(_:for:)` — the same mechanism `Route.isImmersive` uses for
//  pushed screens, so the tab bar is genuinely absent and every scroll view inside gets the
//  right bottom inset, rather than something being drawn on top of it.
//
//  Two of the four screens below belong to other files by design:
//  `GuidedCaptureView` (the guided panorama and the "Load Demo Room" injection) and
//  `RoomAnalysisView` (the structured report). This file only sequences them.
//

import SwiftUI

struct AddRoomView: View {

    @State private var flow = AddRoomFlowModel()
    @State private var confirmsLeaving = false

    @Environment(Router.self) private var router
    @Environment(\.ledge) private var ledge

    var body: some View {
        ZStack {
            switch flow.step {
            case .naming:
                // The shell keeps all three tab roots mounted, so this screen exists from
                // launch whether or not anyone is looking at it. It is told which, because
                // its text field must not take first responder — and raise the keyboard
                // over the Rooms dashboard — until this tab is the selected one.
                AddRoomNameView(
                    name: $flow.roomName,
                    isActive: router.tab == .addRoom
                ) {
                    flow.beginCapture()
                }
                .transition(.opacity)

            case .capturing:
                GuidedCaptureView(
                    roomName: flow.displayName,
                    onFinish: { injectedDemoVideo in
                        flow.finishCapture(injected: injectedDemoVideo)
                    },
                    onCancel: { flow.startOver() })
                .transition(.opacity)

            case .processing:
                AddRoomProcessingView(
                    roomName: flow.displayName,
                    isSceneReady: flow.demo.isSceneReady,
                    onDone: { flow.finishProcessing() })
                .transition(.opacity)

            // The analysis is layered over the room rather than replacing it. Taking the
            // explorer out of the hierarchy would dismantle the `ARView`, and coming back
            // would rebuild it and re-synthesise the image-based lighting — a visible stall
            // and a black frame, to hide a room the user is about to return to.
            case .exploring, .shaking, .analysis:
                DemoExplorerView(
                    model: flow.demo,
                    onExit: { confirmsLeaving = true },
                    roomTitle: flow.displayName,
                    onSeeAnalysis: { flow.showAnalysis() })
                .accessibilityHidden(flow.step == .analysis)
                .transition(.opacity)
            }

            if flow.step == .analysis {
                RoomAnalysisView(
                    roomName: flow.displayName,
                    quake: flow.demo.quake,
                    scene: flow.demo.scene,
                    onBackToRoom: { flow.backToRoom() })
                .background(LedgeColor.canvas.ignoresSafeArea())
                .transition(.move(edge: .bottom))
            }
        }
        .animation(LedgeMotion.sheet, value: flow.step)
        .toolbar(.hidden, for: .navigationBar)
        // `initial: true` so a step reached by a launch argument, or a tab the user comes
        // back to mid-flow, gets the right chrome without waiting for a change.
        .onChange(of: flow.step, initial: true) { _, step in
            router.setTabRootImmersive(step.isImmersive, for: .addRoom)
        }
        // The earthquake is driven entirely by the explorer and the per-frame tick, so this
        // is how the flow finds out it is running.
        .onChange(of: flow.demo.phase) { _, phase in
            flow.noteDemoPhase(phase)
        }
        // The room is written to the library the moment it exists, not when the user
        // leaves — see `AddRoomFlowModel.saveRoomIfNeeded(to:)`.
        .task(id: flow.step) {
            guard flow.step == .exploring else { return }
            await flow.saveRoomIfNeeded(to: ledge.rooms)
        }
        .confirmationDialog(
            "Leave this room?",
            isPresented: $confirmsLeaving,
            titleVisibility: .visible
        ) {
            Button("Scan a different room", role: .destructive) { flow.startOver() }
            Button("Stay here", role: .cancel) {}
        } message: {
            Text("\(flow.displayName) is saved in your Rooms. Starting over builds a new room from a new scan.")
        }
        .task { await flow.applyLaunchOverride() }
    }
}

#Preview("Add room") {
    RootPreviewHost(env: .makePreview(), tab: .addRoom)
}
