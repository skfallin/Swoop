import AppKit

@main
class SwoopApp {
  static func main() {
    migrateDefaults()
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
  }

  /// Carries settings over from the InstantSpaceSwitcher bundle id on first launch of Swoop.
  private static func migrateDefaults() {
    let defaults = UserDefaults.standard
    guard let id = Bundle.main.bundleIdentifier, defaults.persistentDomain(forName: id)?.isEmpty ?? true,
          let old = defaults.persistentDomain(forName: "com.interversehq.InstantSpaceSwitcher") else { return }
    defaults.setPersistentDomain(old, forName: id)
  }
}
