import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension Color {
    #if canImport(UIKit)
    static let patcoSurfaceText = Color(uiColor: .label)
    static let patcoPanel = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .secondarySystemGroupedBackground
            : UIColor(red: 0.98, green: 0.95, blue: 0.90, alpha: 1)
    })
    static let patcoRow = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .tertiarySystemGroupedBackground : .white
    })
    static let patcoAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.62, blue: 0.71, alpha: 1)
            : UIColor(red: 0.42, green: 0.02, blue: 0.11, alpha: 1)
    })
    static let patcoDepartureAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.72, blue: 0.82, alpha: 1)
            : UIColor(red: 0.48, green: 0.16, blue: 0.38, alpha: 1)
    })
    static let patcoSuccess = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemGreen
            : UIColor(red: 0.06, green: 0.34, blue: 0.20, alpha: 1)
    })
    #else
    static let patcoSurfaceText = Color.primary
    static let patcoPanel = patcoCream
    static let patcoRow = Color.white
    static let patcoAccent = patcoWine
    static let patcoDepartureAccent = patcoPlum
    static let patcoSuccess = Color.green
    #endif
    static let patcoWine = Color(red: 0.42, green: 0.02, blue: 0.11)
    static let patcoCharcoal = Color(red: 0.08, green: 0.10, blue: 0.12)
    static let patcoRail = Color(red: 0.15, green: 0.18, blue: 0.21)
    static let patcoGold = Color(red: 1.0, green: 0.73, blue: 0.22)
    static let patcoCream = Color(red: 0.98, green: 0.95, blue: 0.90)
    static let patcoSheet = Color(red: 251.0 / 255, green: 248.0 / 255, blue: 243.0 / 255)
    static let patcoAlertBackground = Color(red: 0.22, green: 0.12, blue: 0.08)
    static let patcoPlum = Color(red: 0.48, green: 0.16, blue: 0.38)
}
