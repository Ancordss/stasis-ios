import SwiftUI
import StasisShared
import StasisProtocol
import StasisTransport
import StasisMedia
import StasisPlayback

@main
struct StasisApp: SwiftUI.App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if model.isPaired {
                    AppsView()
                } else {
                    PairingView()
                }
            }
            .environment(model)
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await model.activate()
            }
        }
    }
}
