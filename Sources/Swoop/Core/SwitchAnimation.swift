import Foundation
import ISS

enum SwitchAnimation: String, CaseIterable {
  case instant, native, fade, slide, zoom, blur

  static let defaultsKey = "switchAnimation"
  static let instantSpeed = 2000.0

  /// Duration multipliers for the custom styles, in popup order.
  static let durationScaleKey = "animationDurationScale"
  static let durationScales: [(title: String, factor: Double)] = [
    ("Relaxed", 1.5), ("Normal", 1), ("Quick", 0.7), ("Snappy", 0.5),
  ]
  static let defaultScaleIndex = 1

  /// Index of a saved factor in `durationScales`; anything unknown means Normal.
  static func scaleIndex(for factor: Double) -> Int {
    durationScales.firstIndex { $0.factor == factor } ?? defaultScaleIndex
  }

  static func durationScale(_ defaults: UserDefaults = .standard) -> Double {
    durationScales[scaleIndex(for: defaults.double(forKey: durationScaleKey))].factor
  }

  var title: String {
    switch self {
    case .instant: return "None (Instant)"
    case .native: return "macOS Native Slide"
    case .fade: return "Fade"
    case .slide: return "Slide"
    case .zoom: return "Zoom"
    case .blur: return "Blur"
    }
  }

  /// Styles that animate our own overlay on top of an instant switch.
  var isCustom: Bool { self != .instant && self != .native }

  /// Styles that show a snapshot of the screen, which needs Screen Recording permission.
  var usesSnapshot: Bool { self == .fade || self == .slide || self == .zoom }

  /// Falls back to what can actually run: Reduce Motion drops movement, a missing permission drops snapshots.
  func effective(captureGranted: Bool, reduceMotion: Bool) -> SwitchAnimation {
    var style = self
    if reduceMotion && (style == .slide || style == .zoom) { style = .fade }
    if style.usesSnapshot && !captureGranted { style = .blur }
    return style
  }

  /// No saved style yet: keep whatever a slower saved gesture speed already gave the user.
  static func parse(_ raw: String?, savedSpeed: Double) -> SwitchAnimation {
    if let raw, let style = SwitchAnimation(rawValue: raw) { return style }
    return savedSpeed > 0 && savedSpeed < instantSpeed ? .native : .instant
  }

  static func stored(_ defaults: UserDefaults = .standard) -> SwitchAnimation {
    parse(defaults.string(forKey: defaultsKey), savedSpeed: defaults.double(forKey: "gestureSpeed"))
  }

  /// Native Slide does nothing at Instant speed or with none saved, so pick "Faster" (60).
  static func ensureNativeSpeed(_ defaults: UserDefaults = .standard) {
    let saved = defaults.double(forKey: "gestureSpeed")
    if saved <= 0 || saved >= instantSpeed { defaults.set(60.0, forKey: "gestureSpeed") }
  }

  /// Only Native Slide uses the saved speed; the others animate over an instant switch.
  static func applyGestureSpeed(_ defaults: UserDefaults = .standard) {
    let saved = defaults.double(forKey: "gestureSpeed")
    iss_set_gesture_speed(stored(defaults) == .native && saved > 0 ? saved : instantSpeed)
  }
}
