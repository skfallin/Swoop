import AppKit
import ISS
import ScreenCaptureKit

/// Hides the Dock's own transition: the switch lands instantly underneath while this overlay animates away.
/// The overlay covers each screen's visible frame, so the menu bar and Dock stay real and never travel with it.
@MainActor
final class SwitchOverlay {
  static let shared = SwitchOverlay()

  private var windows: [CGDirectDisplayID: NSWindow] = [:]
  private var filters: [CGDirectDisplayID: SCContentFilter] = [:]  // building one costs ~15 ms, so keep it
  private var active: NSWindow?
  private var generation = 0
  private var awaitingSnapshot: Int?
  private var awaitingNext: Int?
  private var captureStart: (gen: Int, at: CFTimeInterval)?
  private var spaceChangedAt: CFTimeInterval?
  private let easeOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)

  /// ScreenCaptureKit normally answers in ~30 ms; past this, switching without animation beats a late switch.
  private let captureBudget = 0.07

  private init() {
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.screensChanged() } }
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.spaceChangedAt = CACurrentMediaTime() } }
  }

  static var canCapture: Bool {
    if #available(macOS 14, *) { return CGPreflightScreenCaptureAccess() }
    return false
  }

  /// A capture that never returned must not block switches forever.
  private var captureBusy: Bool {
    captureStart.map { CACurrentMediaTime() - $0.at < 0.5 } ?? false
  }

  /// Builds the filter cache and pays ScreenCaptureKit's slow first capture ahead of the first switch.
  func prepare() {
    guard #available(macOS 14, *), SwitchAnimation.stored().usesSnapshot, Self.canCapture else { return }
    Task { @MainActor in
      for screen in NSScreen.screens {
        if let id = self.displayID(screen) { _ = await self.capture(screen, id) }
      }
    }
  }

  private func screensChanged() {
    filters.removeAll()
    let live = Set(NSScreen.screens.compactMap(displayID))
    for (id, window) in windows where !live.contains(id) {
      if active === window { finish() }
      window.close()
      windows[id] = nil
    }
    prepare()
  }

  /// Returns true when the switch is deferred and will be committed by us; false to post it right away.
  func willSwitch(direction: ISSDirection, steps: UInt32) -> Bool {
    let style = SwitchAnimation.stored().effective(
      captureGranted: Self.canCapture,
      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    // Rapid repeats switch instantly under the running animation instead of cutting it short.
    guard style.isCustom, active == nil, awaitingSnapshot == nil, !captureBusy, let screen = cursorScreen()
    else { return false }

    generation += 1
    let gen = generation
    let window = window(for: screen)
    after(1.5, gen) { self.finish() }  // hard stop, whatever happens below
    let extra = 0.04 * Double(max(steps, 1) - 1)  // multi-step jumps take longer to land
    let quiet = steps > 1 ? 0.06 : 0

    if style == .blur {
      showBlur(on: window)
      after(0.08, gen) {
        self.committed(gen)
        self.whenSettled(gen, settle: 0.05 + extra, quiet: quiet) { self.hideBlur(window, gen) }
      }
      return true
    }

    guard #available(macOS 14, *), let displayID = displayID(screen) else { return false }
    captureStart = (gen, CACurrentMediaTime())
    awaitingSnapshot = gen
    // Never wait on a slow capture: switch without animation instead.
    after(captureBudget, gen) {
      guard self.awaitingSnapshot == gen else { return }
      self.awaitingSnapshot = nil
      self.commit(gen)
    }
    Task { @MainActor in
      let image = await self.capture(screen, displayID)
      if self.captureStart?.gen == gen { self.captureStart = nil }
      guard self.awaitingSnapshot == gen else { return }
      self.awaitingSnapshot = nil
      guard let image else { return self.commit(gen) }
      let sheet = self.showSnapshot(image, on: window, scale: screen.backingScaleFactor)
      // Two frames on screen before the Space changes, so the new Space can't flash through.
      self.after(0.033, gen) {
        self.committed(gen)
        self.whenSettled(gen, settle: 0.08 + extra, quiet: quiet) {
          self.reveal(sheet, on: window, style: style, direction: direction, screen: screen, displayID: displayID)
        }
      }
    }
    return true
  }

  // MARK: Capture

  @available(macOS 14, *)
  private func filter(for id: CGDirectDisplayID) async -> SCContentFilter? {
    let osd = OSDWindow.shared.visibleWindowNumber  // a visible OSD must not end up in the snapshot
    if osd == nil, let cached = filters[id] { return cached }
    guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
      let display = content.displays.first(where: { $0.displayID == id })
    else { return nil }
    let hidden = content.windows.filter { Int($0.windowID) == osd }
    let filter = SCContentFilter(display: display, excludingWindows: hidden)
    if osd == nil { filters[id] = filter }
    return filter
  }

  @available(macOS 14, *)
  private func configuration(for screen: NSScreen) -> SCStreamConfiguration {
    let area = screen.visibleFrame
    let config = SCStreamConfiguration()
    // sourceRect is in display points with a top-left origin.
    config.sourceRect = CGRect(
      x: area.minX - screen.frame.minX, y: screen.frame.maxY - area.maxY, width: area.width, height: area.height)
    config.width = Int(area.width * screen.backingScaleFactor)
    config.height = Int(area.height * screen.backingScaleFactor)
    config.showsCursor = false
    return config
  }

  @available(macOS 14, *)
  private func capture(_ screen: NSScreen, _ id: CGDirectDisplayID) async -> CGImage? {
    guard let filter = await filter(for: id) else { return nil }
    return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration(for: screen))
  }

  /// The Space we just switched to, taken with our own overlay left out.
  @available(macOS 14, *)
  private func captureBeneath(_ screen: NSScreen, _ id: CGDirectDisplayID) async -> CGImage? {
    guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
      let display = content.displays.first(where: { $0.displayID == id })
    else { return nil }
    let mine = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
    let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
    return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration(for: screen))
  }

  // MARK: Overlay

  private func commit(_ gen: Int) {
    if generation == gen { iss_commit_pending_switch() }
  }

  private func committed(_ gen: Int) {
    commit(gen)
    spaceChangedAt = nil
  }

  /// Runs once the new Space is reported active (and quiet, for multi-step jumps), never before `settle`.
  private func whenSettled(
    _ gen: Int, settle: Double, quiet: Double, from start: CFTimeInterval = CACurrentMediaTime(),
    _ run: @escaping @MainActor () -> Void
  ) {
    after(0.02, gen) {
      let now = CACurrentMediaTime()
      let landed = self.spaceChangedAt.map { now - $0 >= quiet } ?? false
      // Fallback: the notification can be missed, so don't wait on it forever.
      if now - start >= settle + 0.3 || (landed && now - start >= settle) { run() }
      else { self.whenSettled(gen, settle: settle, quiet: quiet, from: start, run) }
    }
  }

  private func after(_ seconds: Double, _ gen: Int, _ block: @escaping @MainActor () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
      MainActor.assumeIsolated { if self.generation == gen { block() } }
    }
  }

  private func finish() {
    guard let window = active else { return }
    window.orderOut(nil)
    window.alphaValue = 1
    window.contentView?.subviews.forEach { $0.removeFromSuperview() }
    window.contentView?.layer?.sublayers?.forEach { $0.removeAllAnimations(); $0.contents = nil; $0.removeFromSuperlayer() }
    active = nil
    awaitingSnapshot = nil
    awaitingNext = nil
  }

  private func makeSheet(_ image: CGImage, in window: NSWindow, scale: CGFloat) -> CALayer {
    let sheet = CALayer()
    sheet.frame = window.contentView?.bounds ?? .zero
    sheet.contents = image
    sheet.contentsScale = scale
    window.contentView?.layer?.addSublayer(sheet)
    return sheet
  }

  private func showSnapshot(_ image: CGImage, on window: NSWindow, scale: CGFloat) -> CALayer {
    let sheet = makeSheet(image, in: window, scale: scale)
    sheet.shadowOpacity = 0.35
    sheet.shadowRadius = 24
    sheet.shadowOffset = .zero
    sheet.shadowPath = CGPath(rect: sheet.bounds, transform: nil)
    window.orderFrontRegardless()
    CATransaction.flush()
    active = window
    return sheet
  }

  private func showBlur(on window: NSWindow) {
    let blur = NSVisualEffectView(frame: window.contentView?.bounds ?? .zero)
    blur.autoresizingMask = [.width, .height]
    blur.blendingMode = .behindWindow
    blur.material = .hudWindow
    blur.state = .active
    window.contentView?.addSubview(blur)
    window.alphaValue = 0
    window.orderFrontRegardless()
    active = window
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.08
      ctx.timingFunction = easeOut
      window.animator().alphaValue = 1
    }
  }

  private func hideBlur(_ window: NSWindow, _ gen: Int) {
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.2
      ctx.timingFunction = easeOut
      window.animator().alphaValue = 0
    } completionHandler: {
      // The window is reused: a stale completion must not finish a newer animation.
      MainActor.assumeIsolated { if self.generation == gen, self.active === window { self.finish() } }
    }
  }

  private func reveal(
    _ sheet: CALayer, on window: NSWindow, style: SwitchAnimation, direction: ISSDirection, screen: NSScreen,
    displayID: CGDirectDisplayID
  ) {
    let gen = generation
    guard style == .slide else {
      play(sheet, style: style)
      return after(0.32, gen) { self.finish() }
    }
    // A real push needs the new Space too; if it is late, the old one just slides away.
    guard #available(macOS 14, *) else { return slide(sheet, next: nil, direction: direction, width: screen.visibleFrame.width) }
    awaitingNext = gen
    after(0.12, gen) {
      guard self.awaitingNext == gen else { return }
      self.awaitingNext = nil
      self.slide(sheet, next: nil, direction: direction, width: screen.visibleFrame.width)
    }
    Task { @MainActor in
      let image = await self.captureBeneath(screen, displayID)
      guard self.awaitingNext == gen else { return }
      self.awaitingNext = nil
      let next = image.map { self.makeSheet($0, in: window, scale: screen.backingScaleFactor) }
      self.slide(sheet, next: next, direction: direction, width: screen.visibleFrame.width)
    }
  }

  private func play(_ sheet: CALayer, style: SwitchAnimation) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)  // only our explicit animations should run
    sheet.opacity = 0
    if style == .zoom { sheet.setAffineTransform(CGAffineTransform(scaleX: 0.9, y: 0.9)) }
    CATransaction.commit()
    if style == .zoom { sheet.add(basic("transform.scale", from: 1, to: 0.9, duration: 0.3), forKey: "scale") }
    sheet.add(basic("opacity", from: 1, to: 0, duration: 0.25), forKey: "fade")
  }

  /// Moving right pushes the old Space off to the left; critically damped so it never bounces.
  private func slide(_ old: CALayer, next: CALayer?, direction: ISSDirection, width: CGFloat) {
    let sign: CGFloat = direction == ISSDirectionRight ? -1 : 1
    let travel = sign * width * (next == nil ? 1.05 : 1)  // the card needs extra to clear its shadow
    if next != nil { old.shadowOpacity = 0 }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    old.setAffineTransform(CGAffineTransform(translationX: travel, y: 0))
    next?.setAffineTransform(.identity)
    CATransaction.commit()
    old.add(spring(from: 0, to: travel), forKey: "slide")
    next?.add(spring(from: -sign * width, to: 0), forKey: "slide")
    after(0.32, generation) { self.finish() }
  }

  private func spring(from: CGFloat, to: CGFloat) -> CASpringAnimation {
    let spring = CASpringAnimation(keyPath: "transform.translation.x")
    spring.mass = 1
    spring.stiffness = 480
    spring.damping = 43.8
    spring.fromValue = from
    spring.toValue = to
    spring.duration = 0.3
    return spring
  }

  private func basic(_ keyPath: String, from: Double, to: Double, duration: Double) -> CABasicAnimation {
    let anim = CABasicAnimation(keyPath: keyPath)
    anim.fromValue = from
    anim.toValue = to
    anim.duration = duration
    anim.timingFunction = easeOut
    return anim
  }

  // MARK: Screens and windows

  private func cursorScreen() -> NSScreen? {
    let mouse = NSEvent.mouseLocation
    return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
  }

  private func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
    screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
  }

  private func window(for screen: NSScreen) -> NSWindow {
    let key = displayID(screen) ?? 0
    let window = windows[key] ?? makeWindow()
    windows[key] = window
    window.setFrame(screen.visibleFrame, display: false)
    return window
  }

  private func makeWindow() -> NSWindow {
    let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.animationBehavior = .none
    window.isReleasedWhenClosed = false
    window.level = .screenSaver
    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    let host = NSView()
    host.wantsLayer = true
    window.contentView = host
    return window
  }
}
