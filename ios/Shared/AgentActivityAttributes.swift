import ActivityKit
import Foundation

/// What the Dynamic Island is currently showing.
enum AgentPhase: String, Codable, Hashable {
    case idle
    case working
    case attention
    case done
}

/// One "hub" Live Activity shows the most important Claude Code session.
/// (iOS only lets an app *start* a Live Activity while it is in the foreground,
/// but it can *update* it from the background — so we keep one running.)
struct AgentActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var phase: AgentPhase
        var project: String
        var detail: String
        var prompt: String
        var startedAt: Date
        var updatedAt: Date
        var workingCount: Int
        var sessionCount: Int

        static func idle(sessionCount: Int = 0) -> ContentState {
            ContentState(
                phase: .idle,
                project: "Claude Code",
                detail: "No agents working",
                prompt: "",
                startedAt: Date(),
                updatedAt: Date(),
                workingCount: 0,
                sessionCount: sessionCount
            )
        }
    }

    var title: String
}
