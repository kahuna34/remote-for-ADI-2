import Cocoa
import FlutterMacOS
import CoreMIDI

class MainFlutterWindow: NSWindow {
  private var analyzerCapture: AnalyzerCapture?
  private var hostPlayer: HostPlayer?
  private var midiDevices: FlutterMethodChannel?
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
    if !CommandLine.arguments.contains(where: { $0.hasPrefix("--window=") }) {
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
