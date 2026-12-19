import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AgentIslandWidgetBundle: WidgetBundle {
    var body: some Widget {
        AgentLiveActivity()
    }
}

struct AgentLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            LockScreenView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.75))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(openClaudeURL)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PhaseIcon(phase: s.phase, size: 22)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TrailingStatus(state: s)
                        .font(.system(.body, design: .rounded).weight(.semibold))
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(s.project)
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.detail.isEmpty ? s.phase.label : s.detail)
                            .font(.subheadline)
                            .foregroundStyle(s.phase.color)
                            .lineLimit(1)
                        if !s.prompt.isEmpty {
                            Text("“\(s.prompt)”")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if s.workingCount > 1 {
                            Text("\(s.workingCount) agents working")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                // Idle = nothing in the island (it looks like a normal, empty island).
                if s.phase != .idle {
                    PhaseIcon(phase: s.phase, size: 14)
                }
            } compactTrailing: {
                if s.phase != .idle {
                    TrailingStatus(state: s)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .frame(maxWidth: 46)
                }
            } minimal: {
                if s.phase != .idle {
                    PhaseIcon(phase: s.phase, size: 14)
                }
            }
            .keylineTint(s.phase.color)
            .widgetURL(openClaudeURL)
        }
    }
}

/// Tapping the Live Activity opens Agent Island with this link, which hands off to the Claude app.
/// (Widgets can only open their own app directly.)
private let openClaudeURL = URL(string: "agentisland://open-claude")

struct PhaseIcon: View {
    let phase: AgentPhase
    let size: CGFloat

    var body: some View {
        Image(systemName: phase.symbol)
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(phase.color)
    }
}

/// Elapsed timer while working, otherwise a short status word.
struct TrailingStatus: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        switch state.phase {
        case .working:
            Text(timerInterval: state.startedAt...Date.distantFuture, countsDown: false)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundStyle(state.phase.color)
        case .attention:
            Text("You").foregroundStyle(state.phase.color)
        case .done:
            Text("Done").foregroundStyle(state.phase.color)
        case .idle:
            Text("Idle").foregroundStyle(.secondary)
        }
    }
}

struct LockScreenView: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(state.phase.color.opacity(0.18))
                PhaseIcon(phase: state.phase, size: 20)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(state.project).font(.headline).lineLimit(1)
                    if state.workingCount > 1 {
                        Text("+\(state.workingCount - 1)")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.white.opacity(0.15)))
                    }
                }
                Text(state.detail.isEmpty ? state.phase.label : state.detail)
                    .font(.subheadline)
                    .foregroundStyle(state.phase.color)
                    .lineLimit(1)
                if !state.prompt.isEmpty {
                    Text("“\(state.prompt)”")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            TrailingStatus(state: state)
                .font(.system(.title3, design: .rounded).weight(.semibold))
                .frame(maxWidth: 80, alignment: .trailing)
        }
        .foregroundStyle(.white)
        .padding(14)
    }
}
