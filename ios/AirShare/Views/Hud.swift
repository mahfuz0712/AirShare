import SwiftUI

/// Colours of the Android app's CYAN palette.
enum Hud {
    static let primary = Color(red: 0x19 / 255, green: 0xE3 / 255, blue: 1)
    static let dim = Color(red: 0x3C / 255, green: 0x8A / 255, blue: 0x99 / 255)
    static let bg = Color(red: 0x04 / 255, green: 0x0A / 255, blue: 0x12 / 255)
    static let panel = Color(red: 0x08 / 255, green: 0x14 / 255, blue: 0x1F / 255)
    static let accent = Color(red: 1, green: 0xB0 / 255, blue: 0)
    static let danger = Color(red: 1, green: 0x52 / 255, blue: 0x52 / 255)
    static let good = Color(red: 0x3D / 255, green: 0xDC / 255, blue: 0x84 / 255)
    static let text = Color(red: 0xD6 / 255, green: 0xF8 / 255, blue: 1)
}

struct HudPanel<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.monospaced().bold()).foregroundStyle(Hud.primary)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Hud.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Hud.primary.opacity(0.4)))
    }
}

struct HudScreen<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) { content }.padding(12)
            }
            .background(Hud.bg.ignoresSafeArea())
            .foregroundStyle(Hud.text)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
