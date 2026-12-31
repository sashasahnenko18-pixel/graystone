import SwiftUI

@main
struct PlivkaApp: App {
    @StateObject private var camera = Camera()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            MainView(camera: camera)
                .preferredColorScheme(.dark)
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
                .onAppear { camera.start() }
                .onChange(of: phase) { _, now in
                    if now == .active { camera.setActive(true) } else if now == .background { camera.setActive(false) }
                }
        }
    }
}
