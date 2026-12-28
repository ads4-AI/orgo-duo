import Foundation
import Observation
import OrgoKit

/// How the trackpad behaves, as in the Trackpad pane of a Mac's System Settings. Kept on this phone.
@Observable
final class TrackpadSettings {
    enum Press: String, CaseIterable, Identifiable {
        case off, light, medium, firm
        var id: Self { self }

        /// How much larger than at rest a fingertip's contact must get.
        var ratio: Double? {
            switch self {
            case .off: nil
            case .light: 1.18
            case .medium: 1.3
            case .firm: 1.5
            }
        }
    }

    var press = Press(rawValue: UserDefaults.standard.string(forKey: "press") ?? "") ?? .medium {
        didSet { UserDefaults.standard.set(press.rawValue, forKey: "press") }
    }
    /// A left and a right click button under the trackpad, as laptops used to have.
    var showsButtons = UserDefaults.standard.object(forKey: "showsButtons") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsButtons, forKey: "showsButtons") }
    }
    var speed = UserDefaults.standard.object(forKey: "speed") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(speed, forKey: "speed") }
    }
    var naturalScrolling = UserDefaults.standard.object(forKey: "naturalScrolling") as? Bool ?? true {
        didSet { UserDefaults.standard.set(naturalScrolling, forKey: "naturalScrolling") }
    }
    var swipesPages = UserDefaults.standard.object(forKey: "swipesPages") as? Bool ?? true {
        didSet { UserDefaults.standard.set(swipesPages, forKey: "swipesPages") }
    }
    var smartZoom = UserDefaults.standard.bool(forKey: "smartZoom") {
        didSet { UserDefaults.standard.set(smartZoom, forKey: "smartZoom") }
    }

    var touchOptions: TouchReader.Options {
        var options = TouchReader.Options()
        options.pressRatio = press.ratio
        options.smartZoom = smartZoom
        return options
    }
}
