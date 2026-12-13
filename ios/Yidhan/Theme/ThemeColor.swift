import SwiftUI
import UIKit

extension Color {
    /// A colour that follows the system appearance. Values are 0xRRGGBBAA, written by
    /// npm run theme:generate into Theme.generated.swift. Do not call this with
    /// hand-typed values: colours come from src/themes/.
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            UIColor(rgba: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

private extension UIColor {
    convenience init(rgba: UInt32) {
        self.init(
            red: CGFloat((rgba >> 24) & 0xFF) / 255,
            green: CGFloat((rgba >> 16) & 0xFF) / 255,
            blue: CGFloat((rgba >> 8) & 0xFF) / 255,
            alpha: CGFloat(rgba & 0xFF) / 255
        )
    }
}
