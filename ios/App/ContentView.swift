import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            Group {
                if model.pairing == nil {
                    PairView()
                } else {
                    StatusView()
                }
            }
            .navigationTitle("Agent Island")
        }
    }
}

// MARK: - Pairing

struct PairView: View {
    @EnvironmentObject var model: AppModel
    @State private var link = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Text("Shows what Claude Code on your PC is doing in the Dynamic Island and on the Lock Screen.")
                    .foregroundStyle(.secondary)
            }
            Section("Pair with your PC") {
                Text("On the PC, run `node pair.js` in the agent-island\\pc folder, then scan its QR code with the Camera app — or paste the agentisland:// link here.")
                    .font(.footnote)
                TextField("agentisland://pair?…", text: $link, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.footnote, design: .monospaced))
                Button("Paste from clipboard") {
                    link = UIPasteboard.general.string ?? ""
                }
                Button("Pair") {
                    error = model.pair(with: link) ? nil : "That doesn't look like a valid pairing link."
                }
                .disabled(link.isEmpty)
                if let error {
                    Text(error).foregroundStyle(.red).font(.footnote)
                }
            }
        }
    }
}

// MARK: - Status

struct StatusView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            Section("Status") {
                LabeledContent("Connection", value: model.connection)
                LabeledContent("Last update from PC") {
                    if let at = model.lastEventAt {
                        Text("\(at, style: .relative) ago")
                    } else {
                        Text("None yet")
                    }
                }
                LabeledContent("Live Activity", value: model.activityStatus)
                Toggle("Keep running in background", isOn: $model.keepAliveEnabled)
                Text("Needed for live updates while the phone is locked. Uses a little extra battery.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Extra-reliable (uses location)", isOn: $model.locationKeepAliveEnabled)
                Text("Low-accuracy location keeps iOS from freezing the app. Choose “Always” when asked. Your location is never used or sent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("Background", value: model.keepAliveStatus)
                    .font(.caption)
                Toggle("Tapping the island opens Claude", isOn: $model.openClaudeOnTap)
                Toggle("Hide the island when idle", isOn: $model.hideWhenIdle)
                Text("Removes the Live Activity when nothing is running. Turns itself off if iOS won't let the app start a new one in the background.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Sessions") {
                if model.sortedSessions.isEmpty {
                    Text("No Claude Code sessions yet — send a prompt on your PC.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.sortedSessions) { s in
                    HStack(spacing: 12) {
                        Image(systemName: s.phase.symbol)
                            .foregroundStyle(s.phase.color)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.project).font(.headline)
                            Text(s.detail.isEmpty ? s.phase.label : s.detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if !s.prompt.isEmpty {
                                Text("“\(s.prompt)”").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if s.phase == .working {
                            Text(timerInterval: s.startedAt...Date.distantFuture, countsDown: false)
                                .monospacedDigit()
                                .font(.callout)
                                .foregroundStyle(s.phase.color)
                                .frame(width: 60, alignment: .trailing)
                        }
                    }
                }
            }

            Section("Tools") {
                Button("Run a test on this phone") { model.runLocalTest() }
                Button("Restart Live Activity") {
                    Task { await model.restartHubActivity() }
                }
                Button("Reconnect") { model.restartStream() }
                Button("Unpair", role: .destructive) { model.unpair() }
            }

            Section("Log") {
                ForEach(Array(model.log.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.system(.caption, design: .monospaced))
                }
            }
        }
    }
}
