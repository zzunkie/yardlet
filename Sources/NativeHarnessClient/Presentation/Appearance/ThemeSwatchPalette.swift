import Foundation

extension YardletAccentPreference {
    func swatchPalette(in mode: ThemeMode) -> DesignPalette {
        if let named = designPalette(in: mode) { return named }
        if Self.newDesignCases.contains(self) {
            let own: ThemeMode = mode == .light ? .dark : .light
            if let named = designPalette(in: own) { return named }
        }
        let colors = self.colors(in: mode), standard = DesignPalette.standard(in: mode)
        let accent = colors.accent ?? standard.accent
        guard let background = colors.background, let text = colors.text else {
            var palette = standard
            palette.accent = accent
            return palette
        }
        return DesignPalette(background: background, text: text, accent: accent)
    }
}
