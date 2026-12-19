import BackgroundTasks
import SwiftUI

@main
struct AgentIslandApp: App {
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Wakes the app every ~15+ min if iOS suspended it, to catch up and restart the live connection.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: AppModel.refreshTaskId, using: nil) { task in
            AppModel.scheduleBackgroundRefresh()
            let work = Task { @MainActor in
                await AppModel.shared.backgroundCatchUp()
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    if url.host == "open-claude" {
                        model.openClaude()
                    } else {
                        _ = model.pair(with: url.absoluteString)
                    }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: model.didBecomeActive()
            case .background: model.didEnterBackground()
            default: break
            }
        }
    }
}
