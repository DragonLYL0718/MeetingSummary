import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    // Draw Flutter content under a transparent title bar. An empty unified toolbar makes the
    // bar 52 pt tall, so the traffic lights sit inside the sidebar's top band, clear of its
    // rounded corner. Flutter keeps that band free of controls (see macTitlebar in theme.dart).
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    self.styleMask.insert(.fullSizeContentView)
    self.toolbar = NSToolbar(identifier: "main")
    self.toolbarStyle = .unified
    self.titlebarSeparatorStyle = .none
    self.minSize = NSSize(width: 420, height: 560)

    RegisterGeneratedPlugins(registry: flutterViewController)
    SystemAudio.register(with: flutterViewController.registrar(forPlugin: "SystemAudio"))
    AudioDecoder.register(with: flutterViewController.registrar(forPlugin: "AudioDecoder"))

    super.awakeFromNib()
  }
}
