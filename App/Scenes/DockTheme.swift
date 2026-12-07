import SwiftUI

extension DockThemeTokens {
    static func resolved(for colorScheme: ColorScheme) -> DockThemeTokens {
        colorScheme == .dark ? .dark : .light
    }
}

extension DockTint {
    var color: Color {
        (base == .white ? Color.white : Color.black).opacity(opacity)
    }
}

extension View {
    func dockShadow(_ shadow: DockShadow) -> some View {
        self.shadow(color: shadow.tint.color, radius: shadow.radius, y: shadow.y)
    }
}
