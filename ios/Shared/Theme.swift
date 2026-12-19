import SwiftUI

extension AgentPhase {
    var color: Color {
        switch self {
        case .idle: return Color(white: 0.55)
        case .working: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .attention: return Color(red: 1.0, green: 0.78, blue: 0.2)
        case .done: return Color(red: 0.3, green: 0.82, blue: 0.45)
        }
    }

    var symbol: String {
        switch self {
        case .idle: return "moon.zzz.fill"
        case .working: return "sparkle"
        case .attention: return "hand.raised.fill"
        case .done: return "checkmark.circle.fill"
        }
    }

    var label: String {
        switch self {
        case .idle: return "Idle"
        case .working: return "Working"
        case .attention: return "Needs you"
        case .done: return "Done"
        }
    }
}
