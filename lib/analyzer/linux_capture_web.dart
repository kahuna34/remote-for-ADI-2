class LinuxAnalyzerCapture {
  Stream<Map<String, dynamic>> get events => const Stream.empty();
  Future<void> start() async =>
      throw UnsupportedError('Analyzer unavailable in browser');
  Future<void> stop() async {}
  Future<void> startCalibrationTone() async =>
      throw UnsupportedError('Analyzer unavailable in browser');
  Future<void> stopCalibrationTone() async {}
  Future<void> dispose() async {}
}
