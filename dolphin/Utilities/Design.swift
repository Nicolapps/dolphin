import Foundation
import SwiftUI

/// Sizes and fonts, tuned for each platform: controls and text are smaller on the Mac.
enum Design {
    #if os(macOS)
    /// It's in the toolbar on the Mac.
    static let composerHeight: CGFloat = 36
    static let contentPadding: CGFloat = 24
    static let gridSpacing: CGFloat = 20
    static let gridRowSpacing: CGFloat = 26
    static let cardTitleFont = Font.body.weight(.semibold)
    static let cardDetailFont = Font.callout
    #else
    static let composerHeight: CGFloat = 48
    static let contentPadding: CGFloat = 16
    static let gridSpacing: CGFloat = 14
    static let gridRowSpacing: CGFloat = 22
    static let cardTitleFont = Font.subheadline.weight(.semibold)
    static let cardDetailFont = Font.footnote
    #endif
    static let thumbnailCornerRadius: CGFloat = 12
}
