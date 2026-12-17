import AVFoundation
import CoreAudio
import IOKit
import FlutterMacOS

/// USB-only capture. Neither the system default devices nor their settings are
/// changed. Only PCM is delivered to Dart; there is no monitoring or file output.
final class AnalyzerCapture: NSObject, FlutterStreamHandler {
  private let method: FlutterMethodChannel
  private let events: FlutterEventChannel
  private var children = [String: AnalyzerCapture]()
  private var sink: FlutterEventSink?
  private var engine: AVAudioEngine?
  private var tapInstalled = false
  private var inputDevice: AudioDeviceID?
  private var inputRate: Double = 0
  private var inputChannels: UInt32 = 0
  private var generation = 0
  private var configurationObserver: NSObjectProtocol?
  private var terminationObserver: NSObjectProtocol?
  private var deviceListeners: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
  /// Eigene Warteschlange für CoreAudio-Meldungen. CoreAudio ruft Listener
  /// synchron auf ihrer Queue auf und hält dabei Gerätesperren. Lief das auf
  /// .main, während der Hauptthread gerade die AVAudioEngine freigab (wartet
  /// auf dieselbe Gerätesperre), hingen beide für immer (Host „hängt“, wenn
  /// der ADI-2 USB wechselt, z. B. ans iPhone).
  private let listenerQueue = DispatchQueue(label: "adi2.host.analyzer.listeners")

  init(messenger: FlutterBinaryMessenger, deviceId: String? = nil) {
    let channel = "adi2/analyzer" + (deviceId.map { "/" + $0 } ?? "")
    method = FlutterMethodChannel(name: channel, binaryMessenger: messenger)
    events = FlutterEventChannel(name: channel + "/events", binaryMessenger: messenger)
    super.init()
    events.setStreamHandler(self)
    method.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(false); return }
      switch call.method {
      case "create":
        guard let id = call.arguments as? String,
              id.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
          result(FlutterError(code: "invalid_device", message: nil, details: nil)); return
        }
        if self.children[id] == nil {
          self.children[id] = AnalyzerCapture(messenger: messenger, deviceId: id)
        }
        result(nil)
      case "permission":
        result(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
      case "requestPermission":
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .notDetermined {
          AVCaptureDevice.requestAccess(for: .audio) { allowed in
            DispatchQueue.main.async { result(allowed) }
          }
        } else { result(status == .authorized) }
      case "start":
        let args = call.arguments as? [String: Any]
        self.start(target: args?["deviceName"] as? String); result(nil)
      case "stop": self.stop(); result(nil)
      // Band resolution lives in Dart; Android routing diagnostics do not apply.
      case "setDiagnostics", "setBandResolution": result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
    terminationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.stop() }
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events; return nil
  }
  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stop(); sink = nil; return nil
  }

  private func validInput() -> Bool {
    guard let device = inputDevice, let engine = engine,
          let unit = engine.inputNode.audioUnit else { return false }
    return AdiAudio.isAdi(device) && AdiAudio.currentDevice(unit) == device &&
      engine.inputNode.outputFormat(forBus: 0).sampleRate == inputRate &&
      AdiAudio.channels(device, scope: kAudioDevicePropertyScopeInput) == inputChannels &&
      engine.inputNode.outputFormat(forBus: 0).channelCount == inputChannels
  }

  private func fail(_ status: String) {
    stop(); sink?(["status": status])
  }

  private func watch(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws {
    var address = AdiAudio.address(selector, scope: scope)
    // CoreAudio ruft diesen Block synchron auf listenerQueue auf und wartet
    // darauf. Er springt nur asynchron auf den Hauptthread; Stoppen (Listener
    // entfernen, AVAudioEngine freigeben) passiert erst dort.
    let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
      DispatchQueue.main.async { [weak self] in
        guard let self = self, self.engine != nil else { return }
        if !self.validInput() { self.fail("usbUnavailable") }
      }
    }
    try AdiAudio.check(AudioObjectAddPropertyListenerBlock(object, &address, listenerQueue, listener))
    deviceListeners.append((object, address, listener))
  }

  private func start(target: String? = nil) {
    stop()
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      sink?(["status": "permissionDenied"]); return
    }
    let devices = AdiAudio.devices().filter {
      AdiAudio.isAdi($0) && AdiAudio.channels($0, scope: kAudioDevicePropertyScopeInput) >= 2
    }
    let candidates = AdiCaptureTarget.select(devices, target: target) { device in
      AdiAudio.descriptor(device)
    }
    guard candidates.count == 1, let device = candidates.first else {
      sink?(["status": candidates.isEmpty ? "usbUnavailable" : "analyzer_capture_ambiguous",
             "detail": candidates.isEmpty ? "no_candidates" : "ambiguous_candidates"]); return
    }
    do {
      let audioEngine = AVAudioEngine()
      let input = audioEngine.inputNode
      guard let unit = input.audioUnit else { fail("usbUnavailable"); return }
      var selected = device
      try AdiAudio.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                            kAudioUnitScope_Global, 0, &selected,
                                            UInt32(MemoryLayout<AudioDeviceID>.size)))
      // AVAudioEngine keeps the previous default input's client format after
      // the device changes; the hardware side already reports the ADI-2.
      var clientFormat = input.inputFormat(forBus: 0).streamDescription.pointee
      try AdiAudio.check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output,
                                            1, &clientFormat,
                                            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)))
      let format = input.outputFormat(forBus: 0)
      engine = audioEngine; inputDevice = device; inputRate = format.sampleRate; inputChannels = format.channelCount
      guard validInput(), format.channelCount >= 2, format.sampleRate >= 44100,
            format.commonFormat == .pcmFormatFloat32 else { fail("usbUnavailable"); return }
      let token = generation
      let name = AdiAudio.string(device, kAudioObjectPropertyName) ?? "ADI-2"
      let identity = AdiAudio.identity(device, name: name)
      // Preserve continuous IIR state. A UI stall over 250 ms is an explicit
      // failure, never a splice of disconnected pieces of audio.
      let gate = NSLock()
      var queued = [Double]()
      var pending = false
      var overflow = false
      let captureChannels = Int(format.channelCount)
      guard captureChannels == 2 || captureChannels == 6 || captureChannels == 8 else { fail("usbUnavailable"); return }
      let maxQueuedSamples = Int(format.sampleRate / 4) * captureChannels
      input.installTap(onBus: 0, bufferSize: AVAudioFrameCount((format.sampleRate / 60).rounded()),
                       format: format) { [weak self] buffer, _ in
        guard Int(buffer.format.channelCount) >= captureChannels, let channels = buffer.floatChannelData else { return }
        var stereo = [Double]()
        stereo.reserveCapacity(Int(buffer.frameLength) * captureChannels)
        for i in 0..<Int(buffer.frameLength) {
          for ch in 0..<captureChannels {
            stereo.append(Double(buffer.format.isInterleaved
              ? channels[0][i * Int(buffer.format.channelCount) + ch] : channels[ch][i]))
          }
        }
        gate.lock()
        if queued.count + stereo.count > maxQueuedSamples {
          overflow = true; queued.removeAll(keepingCapacity: true)
        } else if !overflow { queued.append(contentsOf: stereo) }
        if pending { gate.unlock(); return }
        pending = true; gate.unlock()
        DispatchQueue.main.async { [weak self] in
          gate.lock()
          let pcm = queued; let failed = overflow
          queued = []; pending = false
          gate.unlock()
          guard let self = self, self.generation == token else { return }
          guard self.validInput() else { self.fail("usbUnavailable"); return }
          if failed { self.fail("captureFailed"); return }
          self.sink?(["pcm": pcm, "channels": captureChannels, "sampleRate": Int(format.sampleRate), "device": name,
                      "calibrationIdentity": identity, "routeVerified": true])
        }
      }
      tapInstalled = true
      // No connections from input to a mixer or output: capture only.
      audioEngine.prepare()
      try audioEngine.start()
      guard validInput() else { fail("usbUnavailable"); return }
      sink?(["captureDevice": AdiCaptureTarget.logLabel(AdiAudio.descriptor(device), target: target)])
      try watch(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices)
      try watch(device, kAudioDevicePropertyDeviceIsAlive)
      try watch(device, kAudioDevicePropertyNominalSampleRate)
      try watch(device, kAudioDevicePropertyStreamConfiguration, scope: kAudioDevicePropertyScopeInput)
      configurationObserver = NotificationCenter.default.addObserver(
        forName: .AVAudioEngineConfigurationChange, object: audioEngine, queue: .main
      ) { [weak self] _ in
        // Ebenfalls erst nach dem laufenden Aufruf reagieren.
        DispatchQueue.main.async { [weak self] in
        guard let self = self, self.generation == token, self.engine != nil else { return }
        guard self.validInput() else { self.fail("usbUnavailable"); return }
        // Selecting the ADI-2 and its format also reports a change: the same
        // device and format may simply continue.
        if audioEngine.isRunning { return }
        do { try audioEngine.start() } catch { self.fail("captureFailed") }
        }
      }
    } catch { fail("captureFailed") }
  }

  func stop() {
    generation += 1
    if let observer = configurationObserver { NotificationCenter.default.removeObserver(observer) }
    configurationObserver = nil
    for (object, var address, listener) in deviceListeners {
      AudioObjectRemovePropertyListenerBlock(object, &address, listenerQueue, listener)
    }
    deviceListeners.removeAll()
    if let engine = engine {
      if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
      engine.stop()
    }
    tapInstalled = false
    engine = nil; inputDevice = nil; inputRate = 0; inputChannels = 0
  }

  deinit {
    stop()
    if let observer = terminationObserver { NotificationCenter.default.removeObserver(observer) }
  }
}

private enum AdiAudio {
  static func address(_ selector: AudioObjectPropertySelector,
                      scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }
  static func check(_ status: OSStatus) throws {
    if status != noErr { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
  }
  static func uint(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
    var property = address(selector), value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value) == noErr ? value : nil
  }
  static func sampleRate(_ device: AudioDeviceID) -> Double? {
    var property = address(kAudioDevicePropertyNominalSampleRate)
    var rate: Double = 0, size = UInt32(MemoryLayout<Double>.size)
    return AudioObjectGetPropertyData(device, &property, 0, nil, &size, &rate) == noErr ? rate : nil
  }
  static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var property = address(selector)
    var value: CFString = "" as CFString
    var size = UInt32(MemoryLayout<CFString>.size)
    guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value) == noErr else { return nil }
    let text = value as String
    return text.isEmpty ? nil : text
  }
  static func devices() -> [AudioDeviceID] {
    var property = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size) == noErr, size > 0 else { return [] }
    var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    let status = devices.withUnsafeMutableBytes {
      AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &property, 0, nil, &size, $0.baseAddress!)
    }
    return status == noErr ? devices : []
  }
  static func channels(_ device: AudioDeviceID, scope: AudioObjectPropertyScope) -> UInt32 {
    var property = address(kAudioDevicePropertyStreamConfiguration, scope: scope), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(device, &property, 0, nil, &size) == noErr, size > 0 else { return 0 }
    let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { storage.deallocate() }
    guard AudioObjectGetPropertyData(device, &property, 0, nil, &size, storage) == noErr else { return 0 }
    return UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
      .reduce(0) { $0 + $1.mNumberChannels }
  }
  static func descriptor(_ device: AudioDeviceID) -> AdiCaptureTarget.Descriptor {
    let uid = string(device, kAudioDevicePropertyDeviceUID) ?? ""
    return AdiCaptureTarget.Descriptor(
      name: string(device, kAudioObjectPropertyName) ?? "",
      serial: string(device, kAudioObjectPropertySerialNumber) ?? registrySerial(uid: uid),
      identifiers: [uid, string(device, kAudioDevicePropertyModelUID) ?? ""])
  }

  // Resolve only the registry engine belonging to this CoreAudio UID. Searching
  // all USB devices by model would associate the wrong unit with equal models.
  static func registrySerial(uid: String) -> String? {
    guard !uid.isEmpty else { return nil }
    for serviceClass in ["IOAudioEngine", "IOAudioDevice"] {
      var iterator: io_iterator_t = 0
      guard IOServiceGetMatchingServices(kIOMainPortDefault,
        IOServiceMatching(serviceClass), &iterator) == KERN_SUCCESS else { continue }
      defer { IOObjectRelease(iterator) }
      while case let entry = IOIteratorNext(iterator), entry != 0 {
        defer { IOObjectRelease(entry) }
        func property(_ node: io_registry_entry_t, _ key: String) -> String? {
          IORegistryEntryCreateCFProperty(node, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
        }
        guard ["IOAudioEngineGlobalUniqueID", "IOAudioDeviceUID"].contains(where: {
          property(entry, $0) == uid
        }) else { continue }
        var node = entry
        IOObjectRetain(node)
        defer { IOObjectRelease(node) }
        while true {
          if let serial = property(node, "USB Serial Number"), !serial.isEmpty { return serial }
          var parent: io_registry_entry_t = 0
          guard IORegistryEntryGetParentEntry(node, kIOServicePlane, &parent) == KERN_SUCCESS else { break }
          IOObjectRelease(node)
          node = parent
        }
      }
    }
    return nil
  }

  static func isAdi(_ device: AudioDeviceID) -> Bool {
    uint(device, kAudioDevicePropertyDeviceIsAlive) == 1 &&
      uint(device, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeUSB &&
      string(device, kAudioObjectPropertyName)?.range(
        of: "(^|[^a-z0-9])adi[- ]?2($|[^a-z0-9])",
        options: [.regularExpression, .caseInsensitive]) != nil
  }
  static func currentDevice(_ unit: AudioUnit) -> AudioDeviceID? {
    var device: AudioDeviceID = 0, size = UInt32(MemoryLayout<AudioDeviceID>.size)
    return AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                0, &device, &size) == noErr ? device : nil
  }
  static func identity(_ device: AudioDeviceID, name: String) -> [String: Any] {
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    var model = [CChar](repeating: 0, count: max(1, size))
    _ = model.withUnsafeMutableBufferPointer { sysctlbyname("hw.model", $0.baseAddress, &size, nil, 0) }
    var result: [String: Any] = [
      "hostManufacturer": "macOS", "hostModel": "\(String(cString: model)) · \(ProcessInfo.processInfo.hostName)",
      "usbName": name
    ]
    if let serial = string(device, kAudioObjectPropertySerialNumber) { result["usbSerial"] = serial }
    return result
  }
}


// Pure selection logic; the native regression harness uses these same functions.
enum AdiCaptureTarget {
  struct Descriptor {
    let name: String
    let serial: String?
    let identifiers: [String]
  }

  static func serialInName(_ text: String) -> String? {
    guard let range = text.range(of: #"\(\d+\)"#, options: .regularExpression) else { return nil }
    return String(text[range].dropFirst().dropLast())
  }

  static func model(_ text: String) -> String? {
    guard let range = text.range(
      of: #"ADI[-_ ]?2(?:/4|_4)?[-_ ]+(?:DAC|Pro)(?:[-_ ]+(?:EX|SE))?"#,
      options: [.regularExpression, .caseInsensitive]) else { return nil }
    return text[range].lowercased().filter { $0.isLetter || $0.isNumber }
  }

  static func logLabel(_ device: Descriptor, target: String? = nil) -> String {
    let serial = serialInName(device.name) ?? serialInName(target ?? "") ??
      device.serial?.trimmingCharacters(in: .whitespacesAndNewlines)
    // Never log a driver name or UID verbatim: both can contain full serials.
    let suffix = serial.map { String($0.filter { $0.isNumber }.suffix(2)) } ?? ""
    let labels = ["adi2pro": "ADI-2 Pro", "adi2proex": "ADI-2 Pro EX",
                  "adi2dac": "ADI-2 DAC", "adi24proex": "ADI-2/4 Pro EX",
                  "adi24prose": "ADI-2/4 Pro SE"]
    return (labels[model(device.name) ?? ""] ?? "ADI-2") + (suffix.isEmpty ? "" : " ..." + suffix)
  }

  static func score(_ device: Descriptor, target: String?) -> Int {
    guard let target = target else { return 1 }
    // A shortened display label is not a transport identity. Dart restores it
    // from the stable serial key before calling native capture.
    if target.contains("…") || target.contains("...") { return 0 }
    if let wanted = serialInName(target) {
      // The CoreAudio name explicitly identifies the input. A driver serial
      // property may describe a different registry layer or contain whitespace.
      if let named = serialInName(device.name) { return named == wanted ? 2 : 0 }
      if device.serial?.trimmingCharacters(in: .whitespacesAndNewlines) == wanted { return 2 }
      // UID and ModelUID formats vary by driver. Require complete numeric
      // tokens, so serial 001 never matches 1001 or a channel suffix.
      let pattern = "(?<![0-9])" + NSRegularExpression.escapedPattern(for: wanted) + "(?![0-9])"
      if device.identifiers.contains(where: { $0.range(of: pattern, options: .regularExpression) != nil }) {
        return 2
      }
      // A known serial must never fall back to another unit of the same model.
      return 0
    }
    guard let wanted = model(target), wanted == model(device.name) else { return 0 }
    return 1
  }

  static func select<T>(_ devices: [T], target: String?, describe: (T) -> Descriptor) -> [T] {
    let ranked = devices.map { ($0, score(describe($0), target: target)) }
    let best = ranked.map { $0.1 }.max() ?? 0
    return best == 0 ? [] : ranked.filter { $0.1 == best }.map { $0.0 }
  }
}
