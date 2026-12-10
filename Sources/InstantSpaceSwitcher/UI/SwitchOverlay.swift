import AppKit
import ISS
import OSLog
import ScreenCaptureKit

/// Hides the Dock's own transition: the switch lands instantly underneath while this overlay animates away.
/// The overlay covers each screen's visible frame, so the menu bar and Dock stay real and never travel with it.
@MainActor
final class SwitchOverlay {
  static let shared = SwitchOverlay()

  private var windows: [CGDirectDisplayID: NSWindow] = [:]
  private var filters: [CGDirectDisplayID: SCContentFilter] = [:]  // building one costs ~15 ms, so keep it
  private var active: NSWindow?
  private var burst: Burst?
  private var capped = false  // a burst hit its cap: stay instant until switching pauses
  private var lastSwitchAt: CFTimeInterval = 0
  private var generation = 0
  private var awaitingSnapshot: Int?
  private var awaitingNext: Int?
  private var captureStart: (gen: Int, at: CFTimeInterval)?
  private var spaceChangedAt: CFTimeInterval?
  private var speed = 1.0  // duration multiplier for this switch's reveal, from the Animation Speed setting
  private let easeOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
  // Watch with: log stream --level info --predicate 'subsystem == "com.interversehq.InstantSpaceSwitcher"'
  private let log = Logger(subsystem: "com.interversehq.InstantSpaceSwitcher", category: "overlay")

  /// One run of switches under a single overlay: the Space changes underneath it and one reveal plays when switching pauses.
  private struct Burst {
    let window: NSWindow
    let screen: NSScreen
    let style: SwitchAnimation
    var direction: ISSDirection
    var steps: UInt32
    var count = 1
    let start = CACurrentMediaTime()
    var sheet: CALayer?
    var next: CALayer?  // the Slide push's incoming Space, kept across the burst so it never jumps
    var extra: Double { 0.04 * Double(max(steps, 1) - 1) }  // multi-step jumps take longer to land
  }

  /// Holding a key must not freeze the screen behind a stale image for longer than this.
  private let maxBurst = 2.0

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
        _ = self.window(for: screen)  // an (ordered-out) window of ours lets the filter list and exclude the app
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
    guard style.isCustom, let screen = cursorScreen() else { return false }
    let now = CACurrentMediaTime()
    defer { lastSwitchAt = now }
    if capped {
      if now - lastSwitchAt < 0.3 { return false }
      capped = false
    }
    if burst != nil { return coalesce(direction, steps, now) }
    if active != nil || captureBusy {
      log.info("skipped: active=\(self.active != nil) busy=\(self.captureBusy)")
      return false
    }

    generation += 1
    let gen = generation
    speed = SwitchAnimation.durationScale()
    let window = window(for: screen)
    burst = Burst(window: window, screen: screen, style: style, direction: direction, steps: steps)
    armHardStop(gen)

    if style == .blur {
      showBlur(on: window)
      after(0.08, gen) {
        self.committed(gen)
        self.settle(gen)
      }
      return true
    }

    guard #available(macOS 14, *), let displayID = displayID(screen) else { burst = nil; return false }
    let started = CACurrentMediaTime()
    captureStart = (gen, started)
    awaitingSnapshot = gen
    // Never wait on a slow capture: switch without animation instead.
    after(captureBudget, gen) {
      guard self.awaitingSnapshot == gen else { return }
      self.log.info("capture over \(Int(self.captureBudget * 1000)) ms budget -> instant")
      self.instant(gen)
    }
    Task { @MainActor in
      let image = await self.capture(screen, displayID)
      self.log.info("capture \(Int((CACurrentMediaTime() - started) * 1000)) ms")
      if self.captureStart?.gen == gen { self.captureStart = nil }
      guard self.awaitingSnapshot == gen else { return }
      guard let image else {
        self.log.info("capture nil -> instant")
        return self.instant(gen)
      }
      // A coalesced switch was committed early, so a Space change already reported means this may show the wrong Space.
      if (self.burst?.count ?? 1) > 1, self.spaceChangedAt != nil {
        self.log.info("snapshot taken after a Space change -> instant")
        return self.instant(gen)
      }
      self.awaitingSnapshot = nil
      self.burst?.sheet = self.showSnapshot(image, on: window, scale: screen.backingScaleFactor)
      // Two frames on screen before the Space changes, so the new Space can't flash through.
      self.after(0.033, gen) {
        self.committed(gen)
        self.settle(gen)
      }
    }
    return true
  }

  /// A switch during a burst keeps the overlay and lets the Space change underneath; the reveal waits for it to settle.
  private func coalesce(_ direction: ISSDirection, _ steps: UInt32, _ now: CFTimeInterval) -> Bool {
    guard var b = burst else { return false }
    if now - b.start > maxBurst {
      log.info("burst over \(Int(self.maxBurst)) s -> instant")
      capped = true
      interrupt()
      return false
    }
    b.count += 1
    b.direction = direction  // Slide uses the latest direction
    b.steps = steps
    burst = b
    log.info("coalesced: n=\(b.count)")
    spaceChangedAt = nil
    // Capture still in flight: C already posted the first switch, so this one becomes the pending switch and lands once the
    // snapshot shows. Dropping the snapshot instead would make every fast second press instant.
    if awaitingSnapshot != nil { return true }

    // Overlay is up: freeze whatever the reveal had reached, let this switch land now, and reveal once after it settles.
    generation += 1
    awaitingNext = nil
    [b.sheet, b.next].compactMap { $0 }.forEach(freeze)
    if b.style == .blur { fade(b.window, to: 1, duration: 0.08) }
    armHardStop(generation)
    settle(generation)
    return false
  }

  private func armHardStop(_ gen: Int) {
    // Whatever happens below: pre-reveal path (~0.8 s + 0.12 s push capture + extra) plus the scaled reveal.
    after(1.1 + 0.4 * speed + (burst?.extra ?? 0), gen) {
      if self.active != nil { self.log.info("hard stop fired while still active") }
      self.finish()
    }
  }

  /// Once the last switch has settled, the burst ends with one reveal.
  private func settle(_ gen: Int) {
    guard let b = burst else { return }
    let quiet = b.steps > 1 || b.count > 1 ? 0.06 : 0
    whenSettled(gen, settle: (b.style == .blur ? 0.05 : 0.08) + b.extra, quiet: quiet) {
      guard let b = self.burst else { return }
      self.log.info("burst end: n=\(b.count) after \(Int((CACurrentMediaTime() - b.start) * 1000)) ms")
      if b.style == .blur { self.hideBlur(b.window, gen) } else { self.reveal(b) }
    }
  }

  /// Holds a layer where it currently is on screen, so a restarted reveal continues from there.
  private func freeze(_ layer: CALayer) {
    let shown = layer.presentation() ?? layer
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = shown.opacity
    layer.transform = shown.transform
    CATransaction.commit()
    layer.removeAllAnimations()
  }

  // MARK: Capture

  /// One filter per display that leaves our whole app out (OSD, overlays), so none of it is baked into a snapshot.
  @available(macOS 14, *)
  private func filter(for id: CGDirectDisplayID) async -> SCContentFilter? {
    if let cached = filters[id] { return cached }
    guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
      let display = content.displays.first(where: { $0.displayID == id })
    else { return nil }
    let mine = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
    let filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
    // All windows, not just on-screen ones, so our hidden overlay/OSD windows still list the app; if not, retry next time.
    if mine.isEmpty { log.info("filter not cached: app not listed") } else { filters[id] = filter }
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

  // MARK: Overlay

  private func commit(_ gen: Int) {
    if generation == gen { iss_commit_pending_switch() }
  }

  /// Gives up on animating this switch: it lands now.
  private func instant(_ gen: Int) {
    awaitingSnapshot = nil
    burst = nil
    commit(gen)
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
      if now - start >= settle + 0.3 || (landed && now - start >= settle) {
        let ms = Int((now - start) * 1000)
        if landed { self.log.info("settled via notification after \(ms) ms") }
        else { self.log.info("settled via fallback after \(ms) ms") }
        run()
      } else { self.whenSettled(gen, settle: settle, quiet: quiet, from: start, run) }
    }
  }

  private func after(_ seconds: Double, _ gen: Int, _ block: @escaping @MainActor () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
      MainActor.assumeIsolated { if self.generation == gen { block() } }
    }
  }

  private func finish() {
    burst = nil
    awaitingSnapshot = nil
    awaitingNext = nil
    guard let window = active else { return }
    window.orderOut(nil)
    window.alphaValue = 1
    window.contentView?.subviews.forEach { $0.removeFromSuperview() }
    window.contentView?.layer?.sublayers?.forEach { $0.removeAllAnimations(); $0.contents = nil; $0.removeFromSuperlayer() }
    active = nil
  }

  /// Ends the running burst quickly; the bumped generation voids its pending timers and completions.
  private func interrupt() {
    generation += 1
    burst = nil
    awaitingSnapshot = nil
    awaitingNext = nil
    guard let window = active else { return }
    let gen = generation
    after(0.2, gen) { self.finish() }  // backstop in case the completion handler never fires
    fade(window, to: 0, duration: 0.08) { if self.generation == gen, self.active === window { self.finish() } }
  }

  private func fade(_ window: NSWindow, to alpha: CGFloat, duration: Double, then done: (@MainActor () -> Void)? = nil) {
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = duration
      ctx.timingFunction = easeOut
      window.animator().alphaValue = alpha
    } completionHandler: { MainActor.assumeIsolated { done?() } }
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
    fade(window, to: 1, duration: 0.08)  // part of the pre-switch wait, so not scaled by the speed setting
  }

  private func hideBlur(_ window: NSWindow, _ gen: Int) {
    // The window is reused: a stale completion must not finish a newer animation.
    fade(window, to: 0, duration: 0.2 * speed) { if self.generation == gen, self.active === window { self.finish() } }
  }

  private func reveal(_ b: Burst) {
    guard let sheet = b.sheet else { return finish() }
    let gen = generation
    guard b.style == .slide else {
      play(sheet, style: b.style)
      return after(0.32 * speed, gen) { self.finish() }
    }
    // A real push needs the new Space too; if it is late, the old one just slides away.
    let width = b.screen.visibleFrame.width
    guard #available(macOS 14, *), let displayID = displayID(b.screen) else {
      return slide(sheet, next: nil, direction: b.direction, width: width)
    }
    awaitingNext = gen
    after(0.12, gen) {
      guard self.awaitingNext == gen else { return }
      self.log.info("push fallback: next Space capture late")
      self.awaitingNext = nil
      self.burst?.next?.removeFromSuperlayer()  // it shows an earlier Space of this burst
      self.burst?.next = nil
      self.slide(sheet, next: nil, direction: b.direction, width: width)
    }
    Task { @MainActor in
      let image = await self.capture(b.screen, displayID)  // our overlay is excluded by the filter
      guard self.awaitingNext == gen else { return }
      self.awaitingNext = nil
      if let image { self.setNext(image, b) }
      self.slide(sheet, next: self.burst?.next, direction: b.direction, width: width)
    }
  }

  /// Puts the final Space's image in the incoming layer, starting it off-screen unless a frozen one is already moving.
  private func setNext(_ image: CGImage, _ b: Burst) {
    if let next = burst?.next { return next.contents = image }
    let next = makeSheet(image, in: b.window, scale: b.screen.backingScaleFactor)
    next.setAffineTransform(CGAffineTransform(translationX: -slideSign(b.direction) * b.screen.visibleFrame.width, y: 0))
    burst?.next = next
  }

  private func play(_ sheet: CALayer, style: SwitchAnimation) {
    let (opacity, scale) = (sheet.opacity, sheet.affineTransform().a)  // a restarted burst continues from where it froze
    CATransaction.begin()
    CATransaction.setDisableActions(true)  // only our explicit animations should run
    sheet.opacity = 0
    if style == .zoom { sheet.setAffineTransform(CGAffineTransform(scaleX: 0.9, y: 0.9)) }
    CATransaction.commit()
    if style == .zoom { sheet.add(basic("transform.scale", from: Double(scale), to: 0.9, duration: 0.3 * speed), forKey: "scale") }
    sheet.add(basic("opacity", from: Double(opacity), to: 0, duration: 0.25 * speed), forKey: "fade")
  }

  /// Moving right pushes the old Space off to the left; critically damped so it never bounces.
  private func slide(_ old: CALayer, next: CALayer?, direction: ISSDirection, width: CGFloat) {
    let sign = slideSign(direction)
    let (oldFrom, nextFrom) = (old.affineTransform().tx, next?.affineTransform().tx ?? 0)  // non-zero when a burst froze mid-slide
    let travel = sign * width * (next == nil ? 1.05 : 1)  // the card needs extra to clear its shadow
    if next != nil { old.shadowOpacity = 0 }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    old.setAffineTransform(CGAffineTransform(translationX: travel, y: 0))
    next?.setAffineTransform(.identity)
    CATransaction.commit()
    old.add(spring(from: oldFrom, to: travel), forKey: "slide")
    next?.add(spring(from: nextFrom, to: 0), forKey: "slide")
    after(0.32 * speed, generation) { self.finish() }
  }

  private func slideSign(_ direction: ISSDirection) -> CGFloat { direction == ISSDirectionRight ? -1 : 1 }

  private func spring(from: CGFloat, to: CGFloat) -> CASpringAnimation {
    let spring = CASpringAnimation(keyPath: "transform.translation.x")
    // Scaling stiffness by 1/k^2 and damping by 1/k keeps it critically damped while stretching time by k.
    spring.mass = 1
    spring.stiffness = 480 / (speed * speed)
    spring.damping = 43.8 / speed
    spring.fromValue = from
    spring.toValue = to
    spring.duration = 0.3 * speed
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
