import AppKit

/// macOS cannot grant privacy permissions for us, so this gets as close to one click as it allows.
@MainActor
enum Permissions {
  static let accessibilityURL = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
  static let screenCaptureURL = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

  private static var askedScreenCapture = false
  private static var watcher: Timer?

  /// Asks for Screen Recording at most once per launch, then waits for the grant.
  static func requestScreenCapture() {
    guard #available(macOS 14, *), !SwitchOverlay.canCapture else { return }
    guard !askedScreenCapture else { return watchScreenCapture() }
    askedScreenCapture = true
    if !CGRequestScreenCaptureAccess() { NSWorkspace.shared.open(screenCaptureURL) }
    watchScreenCapture()
  }

  /// Screen Recording usually only takes effect after a relaunch, so relaunch as soon as it is granted.
  private static func watchScreenCapture() {
    guard watcher == nil else { return }
    watcher = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
      MainActor.assumeIsolated {
        let granted = SwitchOverlay.canCapture
        guard granted || !SwitchAnimation.stored().usesSnapshot else { return }
        timer.invalidate()
        watcher = nil
        if granted { relaunch() }  // otherwise the user picked a style that no longer needs it
      }
    }
  }

  /// Starts a fresh copy after a short delay (so this one has quit and released its event taps), then quits.
  static func relaunch() {
    let path = Bundle.main.bundlePath
    guard path.hasSuffix(".app") else { return }  // not a bundle (swift run): nothing to reopen
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/sh")
    task.arguments = ["-c", "sleep 1; /usr/bin/open -n \"$0\"", path]
    try? task.run()
    NSApp.terminate(nil)
  }
}
