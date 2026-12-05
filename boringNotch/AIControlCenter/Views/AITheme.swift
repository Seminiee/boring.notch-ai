//
//  AITheme.swift
//  boringNotch – AI Control Center
//
//  Colours from REQUIREMENTS §3.1. Accent colours are design choices, not official brand colours.
//  The notch background itself stays the app's existing black.
//

import SwiftUI

enum AITheme {
    static let card = Color(rgb: 0x1C1C20)
    static let track = Color(rgb: 0x38383E)
    static let secondaryText = Color(rgb: 0xA1A1AA)
    static let primaryText = Color(rgb: 0xF4F4F5)
    static let danger = Color(rgb: 0xF87171)

    static let cardCornerRadius: CGFloat = 12
    static let cardPadding: CGFloat = 8
    static let barHeight: CGFloat = 5

    static func accent(for provider: AIProvider) -> Color {
        switch provider {
        case .codex: return Color(rgb: 0x34D399)
        case .claude: return Color(rgb: 0xD97757)
        case .antigravity: return Color(rgb: 0x818CF8)
        }
    }
}

extension Color {
    /// 0xRRGGBB, sRGB.
    init(rgb: UInt32) {
        self.init(
            .sRGB,
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255,
            opacity: 1
        )
    }
}
