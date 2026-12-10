import AppKit
import ISS
import ScreenCaptureKit

/// Hides the Dock's own transition: the switch lands instantly underneath while this overlay animates away.
@MainActor
final class SwitchOverlay {
  static let shared = SwitchOverlay()

  private var windows: [CGDirectDisplayID: NSWindow] = [:]
  private var active: NSWindow?
  private var generation = 0
  private var awaitingSnapshot: Int?
  private var captureInFlight = false
  private let easeOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)

  private init() {}

  static var canCapture: Bool {
    if #available(macOS 14, *) { return CGPreflightScreenCaptureAccess() }
    return false
  }

  /// Returns true when the switch is deferred and will be committed by us; false to post it right away.
  func willSwitch(direction: ISSDirection, steps: UInt32) -> Bool {
    finish()
    generation += 1
    let gen = generation

    let style = SwitchAnimation.stored().effective(
      captureGranted: Self.canCapture,
      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    // A capture still running means a rapid repeat: don't stack animations, just switch.
    guard style.isCustom, !captureInFlight, let screen = cursorScreen() else { return false }

    let window = window(for: screen)
    after(1.0, gen) { self.finish() }  // hard stop, whatever happens below
    let settle = 0.08 + 0.04 * Double(max(steps, 1) - 1)

    if style == .blur {
      showBlur(on: window)
      after(0.08, gen) {
        self.commit(gen)
        self.after(0.05, gen) { self.hideBlur(window) }
      }
      return true
    }

    guard #available(macOS 14, *), let displayID = displayID(screen) else { return false }
    captureInFlight = true
    awaitingSnapshot = gen
    // Never wait on a slow capture: switch without animation instead.
    after(0.15, gen) {
      guard self.awaitingSnapshot == gen else { return }
      self.awaitingSnapshot = nil
      self.commit(gen)
    }
    Task { @MainActor in
      let image = await self.capture(displayID: displayID)
      self.captureInFlight = false
      guard self.awaitingSnapshot == gen else { return }
      self.awaitingSnapshot = nil
      guard let image else { return self.commit(gen) }
      let sheet = self.showSnapshot(image, on: window, scale: screen.backingScaleFactor)
      self.after(0.016, gen) { self.commit(gen) }  // overlay is on screen before the Space changes
      self.after(settle, gen) { self.reveal(sheet, style: style, direction: direction, width: screen.frame.width) }
    }
    return true
  }

  // MARK: Capture

  @available(macOS 14, *)
  private func capture(displayID: CGDirectDisplayID) async -> CGImage? {
    guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
      let display = content.displays.first(where: { $0.displayID == displayID })
    else { return nil }
    let ours = Set((windows.values.map(\.windowNumber) + [OSDWindow.shared.windowNumber].compactMap { $0 }).map { CGWindowID($0) })
    let filter = SCContentFilter(display: display, excludingWindows: content.windows.filter { ours.contains($0.windowID) })
    let config = SCStreamConfiguration()
    config.width = Int(CGFloat(display.width) * CGFloat(filter.pointPixelScale))
    config.height = Int(CGFloat(display.height) * CGFloat(filter.pointPixelScale))
    config.showsCursor = false
    return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
  }

  // MARK: Overlay

  private func commit(_ gen: Int) {
    if generation == gen { iss_commit_pending_switch() }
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
  }

  private func showSnapshot(_ image: CGImage, on window: NSWindow, scale: CGFloat) -> CALayer {
    let sheet = CALayer()
    sheet.frame = window.contentView?.bounds ?? .zero
    sheet.contents = image
    sheet.contentsScale = scale
    sheet.shadowOpacity = 0.35
    sheet.shadowRadius = 24
    sheet.shadowOffset = .zero
    sheet.shadowPath = CGPath(rect: sheet.bounds, transform: nil)
    window.contentView?.layer?.addSublayer(sheet)
    window.orderFrontRegardless()
    active = window
    return sheet
  }

  private func showBlur(on window: NSWindow) {
    let blur = NSVisualEffectView(frame: window.contentView?.bounds ?? .zero)
    blur.autoresizingMask = [.width, .height]
    blur.blendingMode = .behindWindow
    blur.material = .underWindowBackground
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

  private func hideBlur(_ window: NSWindow) {
    NSAnimationContext.runAnimationGroup { ctx in
      ctx.duration = 0.2
      ctx.timingFunction = easeOut
      window.animator().alphaValue = 0
    } completionHandler: {
      MainActor.assumeIsolated { if self.active === window, window.alphaValue == 0 { self.finish() } }
    }
  }

  private func reveal(_ sheet: CALayer, style: SwitchAnimation, direction: ISSDirection, width: CGFloat) {
    let fade = basic("opacity", from: 1, to: 0, duration: 0.25)
    CATransaction.begin()
    CATransaction.setDisableActions(true)  // only our explicit animations should run
    sheet.opacity = 0
    switch style {
    case .slide:
      // Moving right pushes the old Space off to the left; critically damped so it never bounces.
      let travel = (direction == ISSDirectionRight ? -1.05 : 1.05) * width
      let spring = CASpringAnimation(keyPath: "transform.translation.x")
      spring.mass = 1
      spring.stiffness = 480
      spring.damping = 43.8
      spring.fromValue = 0
      spring.toValue = travel
      spring.duration = 0.3
      sheet.opacity = 1
      sheet.setAffineTransform(CGAffineTransform(translationX: travel, y: 0))
      CATransaction.commit()
      sheet.add(spring, forKey: "slide")
    case .zoom:
      sheet.setAffineTransform(CGAffineTransform(scaleX: 0.9, y: 0.9))
      CATransaction.commit()
      sheet.add(basic("transform.scale", from: 1, to: 0.9, duration: 0.3), forKey: "scale")
      sheet.add(fade, forKey: "fade")
    default:
      CATransaction.commit()
      sheet.add(fade, forKey: "fade")
    }
    let gen = generation
    after(0.32, gen) { self.finish() }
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
    window.setFrame(screen.frame, display: false)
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
