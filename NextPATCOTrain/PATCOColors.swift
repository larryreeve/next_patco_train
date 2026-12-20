import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

extension Color {
    static let patcoTeal = Color(red: 32/255, green: 107/255, blue: 89/255)
    #if canImport(UIKit)
    static let patcoSurfaceText = Color(uiColor: .label)
    static let patcoPanel = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .secondarySystemGroupedBackground
            : UIColor(red: 239/255, green: 232/255, blue: 218/255, alpha: 1)
    })
    static let patcoRow = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .tertiarySystemGroupedBackground : .white
    })
    static let patcoAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1, green: 0.62, blue: 0.71, alpha: 1)
            : UIColor(red: 120/255, green: 14/255, blue: 41/255, alpha: 1)
    })
    static let patcoSuccess = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemGreen
            : UIColor(Color.patcoTeal)
    })
    #else
    static let patcoSurfaceText = Color.primary
    static let patcoPanel = patcoCream
    static let patcoRow = Color.white
    static let patcoAccent = patcoWine
    static let patcoSuccess = patcoTeal
    #endif
    static let patcoDepartureAccent = patcoAccent
    static let patcoWine = Color(red: 120/255, green: 14/255, blue: 41/255)
    static let patcoLiveActivityBackground = Color(red: 103/255, green: 17/255, blue: 39/255)
    static let patcoHeader = Color(red: 132/255, green: 32/255, blue: 64/255)
    static let patcoCharcoal = Color(red: 0.08, green: 0.10, blue: 0.12)
    static let patcoGold = Color(red: 1, green: 192/255, blue: 67/255)
    static let patcoCream = Color(red: 239/255, green: 232/255, blue: 218/255)
    static let patcoSheet = Color(red: 251.0 / 255, green: 248.0 / 255, blue: 243.0 / 255)
    static let patcoAlertBackground = Color(red: 66/255, green: 22/255, blue: 36/255)
}

struct PATCOHomeBackground: View {
    var body: some View {
        LinearGradient(stops: [
            .init(color: .patcoHeader, location: 0.14),
            .init(color: Color(red: 112/255, green: 32/255, blue: 56/255), location: 1)
        ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }
}
