import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    // The empty toolbar positions the traffic lights inside the rounded sidebar.
    // In full screen AppKit would draw it as an opaque strip over Flutter.
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    self.styleMask.insert(.fullSizeContentView)
    self.toolbar = NSToolbar(identifier: "main")
    self.toolbarStyle = .unified
    self.titlebarSeparatorStyle = .none
    self.minSize = NSSize(width: 420, height: 560)

    for event in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(updateToolbarVisibility(_:)), name: event, object: self)
    }
    updateToolbarVisibility()

    RegisterGeneratedPlugins(registry: flutterViewController)
    SystemAudio.register(with: flutterViewController.registrar(forPlugin: "SystemAudio"))
    AudioDecoder.register(with: flutterViewController.registrar(forPlugin: "AudioDecoder"))
    VoiceRecovery.register(with: flutterViewController.registrar(forPlugin: "VoiceRecovery"))
    if #available(macOS 26.0, *) {
      _ = SystemLive(with: flutterViewController.registrar(forPlugin: "SystemLive"))
    }

    super.awakeFromNib()
  }

  @objc private func updateToolbarVisibility(_ notification: Notification? = nil) {
    toolbar?.isVisible = !styleMask.contains(.fullScreen)
  }
}
