import Cocoa
import FlutterMacOS
import CoreMIDI

class MainFlutterWindow: NSWindow {
  private var analyzerCapture: AnalyzerCapture?
  private var hostPlayer: HostPlayer?
  private var midiDevices: FlutterMethodChannel?
  private var hostTray: HostTrayController?
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    (NSApp.delegate as? AppDelegate)?.installWindowChannel(flutterViewController, window: self)
    RegisterGeneratedPlugins(registry: flutterViewController)
    midiDevices = FlutterMethodChannel(name: "adi2.host.midi_devices",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    midiDevices?.setMethodCallHandler { call, result in
      guard call.method == "names" else { result(FlutterMethodNotImplemented); return }
      var names = [String: String]()
      for index in 0..<MIDIGetNumberOfDevices() {
        let device = MIDIGetDevice(index)
        var offline: Int32 = 0
        MIDIObjectGetIntegerProperty(device, kMIDIPropertyOffline, &offline)
        if offline != 0 { continue }
        var name: Unmanaged<CFString>?
        guard MIDIObjectGetStringProperty(device, kMIDIPropertyName, &name) == noErr,
          let name = name?.takeRetainedValue() as String? else { continue }
        for entityIndex in 0..<MIDIDeviceGetNumberOfEntities(device) {
          let entity = MIDIDeviceGetEntity(device, entityIndex)
          let ports = max(MIDIEntityGetNumberOfSources(entity), MIDIEntityGetNumberOfDestinations(entity))
          for port in 0..<ports {
            let id = ports == 1 ? "\(device):\(entityIndex)" : "\(device):\(entityIndex):\(port)"
            names[id] = name
          }
        }
      }
      result(names)
    }
    if hostProcessOwnsTray(CommandLine.arguments) {
      hostTray = HostTrayController(messenger: flutterViewController.engine.binaryMessenger)
      analyzerCapture = AnalyzerCapture(messenger: flutterViewController.engine.binaryMessenger)
      hostPlayer = HostPlayer(messenger: flutterViewController.engine.binaryMessenger)
    }

    super.awakeFromNib()

    // Hintergrundprogramm: Die Flutter-Engine startet erst mit einem
    // sichtbaren Fenster. Deshalb normal öffnen und sofort wieder verstecken.
    DispatchQueue.main.async { [weak self] in
      self?.orderOut(nil)
    }
  }
}

/// Own the displayed NSMenu until tracking and its action have finished.
/// Rebuilding the FFI menu during discovery used to remove listeners for queued
/// clicks. Channel messages carry stable keys and survive menu replacement.
final class HostTrayController: NSObject {
  private let channel: FlutterMethodChannel
  private var statusItem: NSStatusItem?
  private var menu: NSMenu?
  private var tracking = false
  private var pendingMenu: [String: Any]?
  private var selectedKey: String?

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "adi2/host_tray", binaryMessenger: messenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "icon":
        guard let args = call.arguments as? [String: Any],
          let bytes = args["bytes"] as? FlutterStandardTypedData,
          let image = NSImage(data: bytes.data) else {
          result(FlutterError(code: "tray-icon", message: "Invalid tray icon", details: nil))
          return
        }
        if self.statusItem == nil {
          self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
          self.statusItem?.button?.target = self
          self.statusItem?.button?.action = #selector(self.clickStatusItem(_:))
          self.statusItem?.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        image.isTemplate = args["template"] as? Bool ?? true
        image.size = NSSize(width: 18, height: 18)
        self.statusItem?.button?.image = image
        result(nil)
      case "tooltip":
        self.statusItem?.button?.toolTip = call.arguments as? String
        result(nil)
      case "menu":
        if let snapshot = call.arguments as? [String: Any] {
          if self.tracking { self.pendingMenu = snapshot }
          else { self.menu = self.buildMenu(snapshot) }
        }
        result(nil)
      case "popup":
        // Return before entering AppKit's nested tracking loop. Dart must stay
        // free to process discovery and the eventual action message.
        result(nil)
        DispatchQueue.main.async { [weak self] in self?.popup() }
      case "destroy":
        self.menu?.cancelTracking()
        if let item = self.statusItem { NSStatusBar.system.removeStatusItem(item) }
        self.statusItem = nil
        self.menu = nil
        self.pendingMenu = nil
        self.selectedKey = nil
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func buildMenu(_ snapshot: [String: Any]) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    for data in snapshot["items"] as? [[String: Any]] ?? [] {
      if data["type"] as? String == "separator" {
        menu.addItem(.separator())
        continue
      }
      let item = NSMenuItem(title: data["label"] as? String ?? "",
                            action: #selector(selectItem(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = data["key"] as? String
      item.isEnabled = !(data["disabled"] as? Bool ?? false)
      item.state = (data["checked"] as? Bool ?? false) ? .on : .off
      if let submenu = data["submenu"] as? [String: Any] {
        item.submenu = buildMenu(submenu)
      }
      menu.addItem(item)
    }
    return menu
  }

  @objc private func clickStatusItem(_ sender: Any?) {
    channel.invokeMethod(NSApp.currentEvent?.type == .rightMouseUp ? "rightClick" : "leftClick",
                         arguments: nil)
  }

  @objc private func selectItem(_ item: NSMenuItem) {
    guard let key = item.representedObject as? String else { return }
    if tracking {
      // popup() delivers it once popUp has returned.
      selectedKey = key
    } else {
      // Late action after tracking ended: deliver directly.
      trayLog("Tray item (late): \(key)")
      channel.invokeMethod("menu", arguments: key)
    }
  }

  /// Synchronous popup: popUp returns only after tracking ended and the item
  /// action was sent. The local reference keeps the shown menu alive even if
  /// discovery delivers a new snapshot meanwhile.
  private func popup() {
    guard !tracking, let button = statusItem?.button, let shown = menu else {
      trayLog("Tray popup skipped (tracking=\(tracking))")
      return
    }
    trayLog("Tray popup")
    tracking = true
    selectedKey = nil
    button.highlight(true)
    shown.popUp(positioning: nil,
                at: NSPoint(x: 0, y: button.bounds.height + 5),
                in: button)
    button.highlight(false)
    tracking = false
    if let snapshot = pendingMenu {
      pendingMenu = nil
      menu = buildMenu(snapshot)
    }
    if let key = selectedKey {
      selectedKey = nil
      trayLog("Tray item: \(key)")
      channel.invokeMethod("menu", arguments: key)
    }
  }
}

private func trayLog(_ message: String) {
  let url = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/Remote for ADI-2 Host.log")
  let stamp = ISO8601DateFormatter().string(from: Date())
  guard let data = "\(stamp) [\(getpid())] \(message)\n".data(using: .utf8),
    let handle = try? FileHandle(forWritingTo: url) else { return }
  handle.seekToEndOfFile()
  handle.write(data)
  try? handle.close()
}
