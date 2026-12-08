import AppKit
import SwiftUI

extension Font {
    @MainActor
    static func popup(name: String, size: CGFloat) -> Font {
        Font(NSFont.popup(name: name, size: size))
    }
}

extension NSFont {
    @MainActor
    static func popup(name: String, size: CGFloat) -> NSFont {
        guard !name.isEmpty else { return .systemFont(ofSize: size) }
        if let familyFont = NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size) {
            return familyFont
        }
        return NSFont(name: name, size: size) ?? .systemFont(ofSize: size)
    }

    var lineHeight: CGFloat {
        ceil(ascender - descender + leading)
    }
}
