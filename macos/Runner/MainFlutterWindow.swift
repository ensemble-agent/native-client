import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    #if DEBUG
    logDisplayRefreshRate()
    NotificationCenter.default.addObserver(
      forName: NSWindow.didChangeScreenNotification,
      object: self,
      queue: .main
    ) { [weak self] _ in
      self?.logDisplayRefreshRate()
    }
    #endif

    super.awakeFromNib()
  }

  #if DEBUG
  private func logDisplayRefreshRate() {
    if #available(macOS 12.0, *), let screen = self.screen {
      NSLog("[Ensemble] macOS display maxFPS=%ld", screen.maximumFramesPerSecond)
    }
  }
  #endif
}
