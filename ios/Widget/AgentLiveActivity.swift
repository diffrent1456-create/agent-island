import ActivityKit
import SwiftUI
import WidgetKit

@main
struct AgentIslandWidgetBundle: WidgetBundle {
    var body: some Widget {
        AgentLiveActivity()
    }
}

/// Claude-ish orange used for the brand mark.
let claudeOrange = Color(red: 0.85, green: 0.47, blue: 0.34)

/// Tapping the Live Activity opens Agent Island with this link, which hands off to the Claude app.
/// (Widgets can only open their own app directly.)
private let openClaudeURL = URL(string: "agentisland://open-claude")

struct AgentLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            LockScreenView(state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.8))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(openClaudeURL)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                // Top row (beside the camera) holds only the icon and the timer, which always fit.
                // Everything with text sits underneath the camera, so nothing gets cut off.
                DynamicIslandExpandedRegion(.leading) {
                    CodeMark(size: 18)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StatusBadge(state: s, large: true)
                        .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Claude Code")
                            .font(.system(.headline, design: .rounded))
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Image(systemName: "folder.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(s.project)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            if s.workingCount > 1 {
                                Text("+\(s.workingCount - 1) working")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(s.detail.isEmpty ? s.phase.label : s.detail)
                            .font(.caption)
                            .foregroundStyle(s.phase.color)
                            .lineLimit(1)
                        if !s.prompt.isEmpty {
                            Text("“\(s.prompt)”")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.top, 2)
                }
            } compactLeading: {
                CodeMark(size: 13)
                    .padding(.leading, 2)
            } compactTrailing: {
                StatusBadge(state: s, large: false)
            } minimal: {
                CodeMark(size: 12, color: s.phase == .working ? claudeOrange : s.phase.color)
            }
            .keylineTint(claudeOrange)
            .widgetURL(openClaudeURL)
        }
    }
}

/// The `</>` Claude Code mark.
struct CodeMark: View {
    let size: CGFloat
    var color: Color = claudeOrange

    var body: some View {
        Image(systemName: "chevron.left.forwardslash.chevron.right")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(color)
    }
}

/// Right-hand status: elapsed timer while working, otherwise a short state.
struct StatusBadge: View {
    let state: AgentActivityAttributes.ContentState
    let large: Bool

    var body: some View {
        let font: Font = large
            ? .system(.body, design: .rounded).weight(.semibold)
            : .system(size: 13, weight: .semibold, design: .rounded)
        switch state.phase {
        case .working:
            Text(timerInterval: state.startedAt...Date.distantFuture, countsDown: false)
                .font(font)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundStyle(claudeOrange)
                .frame(maxWidth: large ? 70 : 44, alignment: .trailing)
        case .attention:
            Label(large ? "Needs you" : "You", systemImage: "hand.raised.fill")
                .labelStyle(.titleAndIcon)
                .font(font)
                .foregroundStyle(state.phase.color)
        case .done:
            if large {
                Label("Done", systemImage: "checkmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(font)
                    .foregroundStyle(state.phase.color)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(font)
                    .foregroundStyle(state.phase.color)
            }
        case .idle:
            Text("Idle").font(font).foregroundStyle(.secondary)
        }
    }
}

struct LockScreenView: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(claudeOrange.opacity(0.18))
                CodeMark(size: 17)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    // Never wraps: the project name gives up space (and truncates) instead.
                    Text("Claude Code")
                        .font(.headline)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text("· \(state.project)")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(-1)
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
            StatusBadge(state: state, large: true)
        }
        .foregroundStyle(.white)
        .padding(14)
    }
}
