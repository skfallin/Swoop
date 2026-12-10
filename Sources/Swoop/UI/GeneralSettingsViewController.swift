import AppKit
import ISS
import ServiceManagement

final class GeneralSettingsViewController: NSViewController {
  private let showOSDCheckbox = NSButton(
    checkboxWithTitle: "Show on-screen display when switching spaces", target: nil, action: nil)
  private let osdDurationPopup = NSPopUpButton()
  private let osdDurationLabel = NSTextField(labelWithString: "Duration:")
  private let overlayDetectionCheckbox = NSButton(
    checkboxWithTitle: "Enable Mission Control/Exposé detection (experimental)", target: nil, action: nil)
  private let showOSDInMissionControlCheckbox = NSButton(
    checkboxWithTitle: "Show on-screen display in Mission Control", target: nil, action: nil)
  private let swipeOverrideCheckbox = NSButton(
    checkboxWithTitle: "Override swipe gesture", target: nil, action: nil)
  private let animationPopup = NSPopUpButton()
  private let animationNote = NSTextField(
    wrappingLabelWithString: "Screen Recording is needed for this style. Blur is used until it is granted.")
  private lazy var animationNoteStack: NSStackView = {
    let open = NSButton(title: "Open System Settings", target: self, action: #selector(openScreenCaptureSettings))
    let relaunch = NSButton(title: "Relaunch", target: self, action: #selector(relaunchApp))
    let buttons = NSStackView(views: [open, relaunch])
    buttons.spacing = 8
    let stack = NSStackView(views: [animationNote, buttons])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 6
    return stack
  }()
  private var animationNoteRow: NSGridRow?
  private let animationSpeedPopup = NSPopUpButton()
  private var animationSpeedRow: NSGridRow?
  private let animationScalePopup = NSPopUpButton()
  private var animationScaleRow: NSGridRow?
  private let launchAtLoginCheckbox = NSButton(
    checkboxWithTitle: "Launch at login", target: nil, action: nil)
  private let hideMenuBarIconCheckbox = NSButton(
    checkboxWithTitle: "Hide menu bar icon", target: nil, action: nil)

  private let durationPresets = [100, 200, 300, 500, 750, 1000]
  private let animationSpeedOptions = ["Normal", "Fast", "Faster", "Fastest", "Instant"]
  private let animationSpeedValues: [Double] = [40.0, 50.0, 60.0, 80.0, 2000.0]

  private let defaults = UserDefaults.standard

  override func loadView() {
    self.view = FormView()
  }

  override func viewDidLoad() {
    super.viewDidLoad()

    setupUI()
    loadSettings()
  }

  private func setupUI() {
    guard let formView = view as? FormView else { return }

    if formView.hasRows { return }

    // Targets/Actions
    showOSDCheckbox.target = self
    showOSDCheckbox.action = #selector(showOSDChanged)
    osdDurationPopup.target = self
    osdDurationPopup.action = #selector(osdDurationChanged)
    overlayDetectionCheckbox.target = self
    overlayDetectionCheckbox.action = #selector(overlayDetectionChanged)
    showOSDInMissionControlCheckbox.target = self
    showOSDInMissionControlCheckbox.action = #selector(showOSDInMissionControlChanged)
    swipeOverrideCheckbox.target = self
    swipeOverrideCheckbox.action = #selector(swipeOverrideChanged)
    animationPopup.target = self
    animationPopup.action = #selector(animationChanged)
    animationSpeedPopup.target = self
    animationSpeedPopup.action = #selector(animationSpeedChanged)
    animationScalePopup.target = self
    animationScalePopup.action = #selector(animationScaleChanged)
    animationNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    animationNote.textColor = .secondaryLabelColor
    animationNote.preferredMaxLayoutWidth = 320
    launchAtLoginCheckbox.target = self
    launchAtLoginCheckbox.action = #selector(launchAtLoginChanged)
    hideMenuBarIconCheckbox.target = self
    hideMenuBarIconCheckbox.action = #selector(hideMenuBarIconChanged)

    // Populate data
    for duration in durationPresets { osdDurationPopup.addItem(withTitle: "\(duration)ms") }
    for style in SwitchAnimation.allCases { animationPopup.addItem(withTitle: style.title) }
    for speed in animationSpeedOptions { animationSpeedPopup.addItem(withTitle: speed) }
    for scale in SwitchAnimation.durationScales { animationScalePopup.addItem(withTitle: scale.title) }

    // System
    let systemLabel = NSTextField(labelWithString: "System:")
    formView.addRow(label: systemLabel, control: launchAtLoginCheckbox)
    formView.addRow(label: nil, control: hideMenuBarIconCheckbox)
    formView.addRow(label: nil, control: swipeOverrideCheckbox)

    let experimentalTitle = NSMutableAttributedString(string: "Enable Mission Control/Exposé detection\n")
    let sublabel = NSAttributedString(
      string: "Experimental—may be flaky",
      attributes: [
        .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
        .foregroundColor: NSColor.secondaryLabelColor
      ])
    experimentalTitle.append(sublabel)
    overlayDetectionCheckbox.attributedTitle = experimentalTitle
    
    formView.addRow(label: nil, control: overlayDetectionCheckbox)
    formView.addSectionSpacing()

    // Animation
    formView.addRow(label: NSTextField(labelWithString: "Switch Animation:"), control: animationPopup)
    animationNoteRow = formView.addRow(label: nil, control: animationNoteStack)
    animationScaleRow = formView.addRow(label: NSTextField(labelWithString: "Animation Speed:"), control: animationScalePopup)
    animationSpeedRow = formView.addRow(label: NSTextField(labelWithString: "Native Slide Speed:"), control: animationSpeedPopup)
    formView.addSectionSpacing()

    // OSD
    let osdLabel = NSTextField(labelWithString: "On-Screen Display:")
    showOSDCheckbox.title = "Show for"
    showOSDInMissionControlCheckbox.title = "Show in Mission Control"
    
    let osdContainer = NSStackView()
    osdContainer.orientation = .horizontal
    osdContainer.spacing = 8
    osdContainer.addArrangedSubview(showOSDCheckbox)
    osdContainer.addArrangedSubview(osdDurationPopup)
    osdContainer.addArrangedSubview(NSTextField(labelWithString: "when switching spaces"))
    
    formView.addRow(label: osdLabel, control: osdContainer)
    formView.addRow(label: nil, control: showOSDInMissionControlCheckbox)
  }

  private func loadSettings() {
    let showOSD = defaults.bool(forKey: "showOSD")
    showOSDCheckbox.state = showOSD ? .on : .off

    let durationMs = defaults.object(forKey: "osdDurationMs") as? Int ?? 200
    if let index = durationPresets.firstIndex(of: durationMs) {
      osdDurationPopup.selectItem(at: index)
    } else {
      osdDurationPopup.selectItem(at: 1)
    }

    osdDurationPopup.isEnabled = showOSD
    overlayDetectionCheckbox.state = defaults.object(forKey: "overlayDetectionEnabled") as? Bool ?? true ? .on : .off
    let overlayDetectionEnabled = overlayDetectionCheckbox.state == .on
    showOSDInMissionControlCheckbox.isEnabled = showOSD && overlayDetectionEnabled
    showOSDInMissionControlCheckbox.state = defaults.bool(forKey: "showOSDInMissionControl") ? .on : .off

    hideMenuBarIconCheckbox.state = defaults.bool(forKey: "hideMenuBarIcon") ? .on : .off
    swipeOverrideCheckbox.state = defaults.bool(forKey: "swipeOverride") ? .on : .off

    refreshAnimationControls()

    launchAtLoginCheckbox.state = SMAppService.mainApp.status == .enabled ? .on : .off
  }

  override func viewWillAppear() {
    super.viewWillAppear()
    refreshAnimationControls()  // permission may have been granted in System Settings meanwhile
  }

  private func refreshAnimationControls() {
    let style = SwitchAnimation.stored(defaults)
    if let index = SwitchAnimation.allCases.firstIndex(of: style) { animationPopup.selectItem(at: index) }
    // Hide the row of the popup that doesn't apply: Native Slide has its own speed, the custom styles share a scale.
    animationSpeedRow?.isHidden = style != .native
    animationScaleRow?.isHidden = !style.isCustom
    animationScalePopup.selectItem(at: SwitchAnimation.scaleIndex(for: defaults.double(forKey: SwitchAnimation.durationScaleKey)))
    let speed = defaults.double(forKey: "gestureSpeed")
    animationSpeedPopup.selectItem(at: animationSpeedValues.firstIndex(of: speed) ?? animationSpeedValues.count - 1)
    // Hide the row, not just the control, or it leaves a gap.
    animationNoteRow?.isHidden = !(style.usesSnapshot && !SwitchOverlay.canCapture)
  }

  @objc private func openScreenCaptureSettings() {
    NSWorkspace.shared.open(Permissions.screenCaptureURL)
  }

  @objc private func relaunchApp() {
    Permissions.relaunch()
  }

  @objc private func animationChanged(_ sender: NSPopUpButton) {
    let index = sender.indexOfSelectedItem
    guard SwitchAnimation.allCases.indices.contains(index) else { return }
    let style = SwitchAnimation.allCases[index]
    defaults.set(style.rawValue, forKey: SwitchAnimation.defaultsKey)
    if style == .native { SwitchAnimation.ensureNativeSpeed(defaults) }
    SwitchAnimation.applyGestureSpeed(defaults)
    if style.usesSnapshot {
      Permissions.requestScreenCapture()
      SwitchOverlay.shared.prepare()
    }
    refreshAnimationControls()
  }

  @objc private func showOSDChanged(_ sender: NSButton) {
    let isEnabled = sender.state == .on
    defaults.set(isEnabled, forKey: "showOSD")
    osdDurationPopup.isEnabled = isEnabled
    let overlayDetectionEnabled = overlayDetectionCheckbox.state == .on
    showOSDInMissionControlCheckbox.isEnabled = isEnabled && overlayDetectionEnabled
  }

  @objc private func overlayDetectionChanged(_ sender: NSButton) {
    let isEnabled = sender.state == .on
    defaults.set(isEnabled, forKey: "overlayDetectionEnabled")
    let showOSDEnabled = showOSDCheckbox.state == .on
    showOSDInMissionControlCheckbox.isEnabled = showOSDEnabled && isEnabled
    iss_set_overlay_detection_enabled(isEnabled)
  }

  @objc private func showOSDInMissionControlChanged(_ sender: NSButton) {
    defaults.set(sender.state == .on, forKey: "showOSDInMissionControl")
  }

  @objc private func osdDurationChanged(_ sender: NSPopUpButton) {
    let index = sender.indexOfSelectedItem
    guard index >= 0 && index < durationPresets.count else { return }
    let duration = durationPresets[index]
    defaults.set(duration, forKey: "osdDurationMs")
  }

  @objc private func swipeOverrideChanged(_ sender: NSButton) {
    let isEnabled = sender.state == .on
    defaults.set(isEnabled, forKey: "swipeOverride")
    iss_set_swipe_override(isEnabled)
  }

  @objc private func animationScaleChanged(_ sender: NSPopUpButton) {
    guard SwitchAnimation.durationScales.indices.contains(sender.indexOfSelectedItem) else { return }
    defaults.set(SwitchAnimation.durationScales[sender.indexOfSelectedItem].factor, forKey: SwitchAnimation.durationScaleKey)
  }

  @objc private func animationSpeedChanged(_ sender: NSPopUpButton) {
    let index = sender.indexOfSelectedItem
    guard index >= 0 && index < animationSpeedOptions.count else { return }

    var velocity: Double
    if index < animationSpeedValues.count {
      velocity = animationSpeedValues[index]
    } else {
      velocity = 2000.0
    }

    defaults.set(velocity, forKey: "gestureSpeed")
    SwitchAnimation.applyGestureSpeed(defaults)
  }

  @objc private func hideMenuBarIconChanged(_ sender: NSButton) {
    let hide = sender.state == .on
    defaults.set(hide, forKey: "hideMenuBarIcon")
    (NSApp.delegate as? AppDelegate)?.setMenuBarIconVisible(!hide)
  }

  @objc private func launchAtLoginChanged(_ sender: NSButton) {
    let shouldEnable = sender.state == .on

    do {
      if shouldEnable {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      NSSound.beep()
      sender.state = shouldEnable ? .off : .on

      let alert = NSAlert()
      alert.messageText = "Failed to \(shouldEnable ? "enable" : "disable") launch at login"
      alert.informativeText = error.localizedDescription
      alert.alertStyle = .warning
      alert.runModal()
    }
  }
}
