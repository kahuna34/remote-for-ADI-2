class LinuxAnalyzerCapture {
  LinuxAnalyzerCapture({
    bool Function()? useSystemRate,
    bool Function()? allowStandby,
    void Function(bool)? onStandbyChanged,
    this.deviceName,
    this.elapsed,
    this.readDmi,
    this.deviceRate,
    Function? run,
    Function? startProcess,
  });
  final int? Function()? deviceRate;
  final String? deviceName;
  final Duration Function()? elapsed;
  final Future<String> Function(String)? readDmi;
  Stream<Map<String, dynamic>> get events => const Stream.empty();
  Future<void> start() async =>
      throw UnsupportedError('Analyzer unavailable in browser');
  Future<void> stop() async {}
  Future<void> startCalibrationTone() async =>
      throw UnsupportedError('Analyzer unavailable in browser');
  Future<void> stopCalibrationTone() async {}
  Future<void> dispose() async {}
}
