import CoreGraphics
import Foundation

/// Persists the Quick Access panel's last user-positioned window origin in the app's defaults.
public enum PanelPlacementStore {
    public static let originKey = "quickAccessPanelOrigin"

    public static func origin(in defaults: UserDefaults) -> CGPoint? {
        guard let values = defaults.array(forKey: originKey), values.count == 2,
              let x = coordinate(values[0]),
              let y = coordinate(values[1]) else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// Foundation bridges Bool through NSNumber, so reject booleans before reading coordinates.
    private static func coordinate(_ value: Any) -> Double? {
        guard !(value is Bool), let number = value as? NSNumber else { return nil }
        let coordinate = number.doubleValue
        return coordinate.isFinite ? coordinate : nil
    }

    public static func save(_ origin: CGPoint, in defaults: UserDefaults) {
        guard origin.x.isFinite, origin.y.isFinite else { return }
        defaults.set([origin.x, origin.y], forKey: originKey)
    }

    public static func clear(in defaults: UserDefaults) {
        defaults.removeObject(forKey: originKey)
    }
}
