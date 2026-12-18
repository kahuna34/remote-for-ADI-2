import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private var windowChannel: FlutterMethodChannel?
  private var surfaceReady = false
  private var pendingReopen = false
  private var presence = HostWindowPresence<ObjectIdentifier>()
  private var hostWindows: [ObjectIdentifier: NSWindow] = [:]
  private var windowObservers: [NSObjectProtocol] = []

  private func updateActivationPolicy() {
    NSApp.setActivationPolicy(presence.regular ? .regular : .accessory)
  }

  private func present(_ window: NSWindow) {
    presence.present(ObjectIdentifier(window))
    updateActivationPolicy()
    // A tray action must reach the current Space even if a device child was
    // left visible while this process's main window was hidden.
    let behavior = window.collectionBehavior
    window.collectionBehavior = behavior.subtracting(.canJoinAllSpaces)
      .union(.moveToActiveSpace)
    if window.isMiniaturized { window.deminiaturize(nil) }
    NSApp.unhide(nil)
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    window.collectionBehavior = behavior
  }

  private func hide(_ window: NSWindow) {
    presence.hide(ObjectIdentifier(window))
    updateActivationPolicy()
  }

  func installWindowChannel(_ controller: FlutterViewController, window: NSWindow) {
    hostWindows[ObjectIdentifier(window)] = window
    windowObservers.append(NotificationCenter.default.addObserver(
      forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
    ) { [weak self, weak window] _ in
      guard let self = self, let window = window,
        self.presence.regular else { return }
      self.presence.present(ObjectIdentifier(window))
    })
    windowObservers.append(NotificationCenter.default.addObserver(
      forName: NSWindow.willCloseNotification, object: window, queue: .main
    ) { [weak self, weak window] _ in
      guard let self = self, let window = window else { return }
      self.hide(window)
      self.hostWindows.removeValue(forKey: ObjectIdentifier(window))
    })
    let channel = FlutterMethodChannel(name: "adi2/host_window",
                                      binaryMessenger: controller.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self, weak window] call, result in
      guard let window = window else { result(nil); return }
      switch call.method {
      case "ready":
        self?.surfaceReady = true
        if self?.pendingReopen == true {
          self?.pendingReopen = false
          self?.windowChannel?.invokeMethod("reopen", arguments: nil)
        }
        result(nil)
      case "present":
        self?.present(window)
        result(nil)
      case "hide":
        window.orderOut(nil)
        self?.hide(window)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    windowChannel = channel
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication,
                                             hasVisibleWindows flag: Bool) -> Bool {
    // Keep the current surface (including management/start windows), and also
    // restore minimized auxiliary windows without needing a Dart reopen hook.
    if let id = presence.lastPresented, let window = hostWindows[id] {
      present(window)
      return false
    }
    // Finder may reopen an existing bundle without launching another process.
    if surfaceReady {
      windowChannel?.invokeMethod("reopen", arguments: nil)
    } else {
      pendingReopen = true
    }
    return false
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
