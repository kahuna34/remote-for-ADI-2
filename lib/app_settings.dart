// Einstellungen der App selbst (nicht des Geräts), gespeichert auf dem Handy.

import 'eq/eq_library_feature.dart';
import 'device_view_preferences.dart';

import 'dart:convert';
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'easy/easy_layout.dart';
import 'main_view_colors.dart';
import 'analyzer/header_content.dart';
import 'analyzer/analyzer_dsp.dart';
import 'protocol/adi2_params.dart';

/// Gemeinsame Hauptanzeige: Smartphones behandeln „both“ als Spektrum.
enum AnalyzerMainView { spectrum, levels, both }

enum TabletExtraContent { eq, analyzer, status, player }

enum BrowserInterface { automatic, desktop, phone }

class AppSettings extends ChangeNotifier {
  AppSettings._();
  static final AppSettings instance = AppSettings._();
  String? devicePreferenceNamespace;
  Future<SharedPreferences> _preferences() async {
    final prefs = await SharedPreferences.getInstance();
    final namespace = devicePreferenceNamespace;
    return namespace == null ? prefs : DeviceViewPreferences(prefs, namespace);
  }

  static const safetyNoticeVersion = 1;
  int safetyNoticeAccepted = 0;
  final Set<String> _eqFavorites = {};
  Set<String> get eqFavorites => Set.unmodifiable(_eqFavorites);

  Future<void> loadSafetyNotice() async {
    final prefs = await _preferences();
    safetyNoticeAccepted = prefs.getInt('safety_notice_version') ?? 0;
  }

  Future<void> acceptSafetyNotice() async {
    final prefs = await _preferences();
    if (!await prefs.setInt('safety_notice_version', safetyNoticeVersion)) {
      throw StateError('Safety notice acceptance could not be saved');
    }
    safetyNoticeAccepted = safetyNoticeVersion;
    notifyListeners();
  }

  Future<void> toggleEqFavorite(String key) {
    if (!_eqFavorites.remove(key)) _eqFavorites.add(key);
    final stored = _eqFavorites.toList()..sort();
    notifyListeners();
    return _persistEasy((prefs) => prefs.setStringList('eq_favorites', stored));
  }

  /// Desktop design is a host-only presentation preference.
  bool desktopDesign = true;

  BrowserInterface browserInterface = BrowserInterface.automatic;

  bool browserUsesDesktop(Size window) => switch (browserInterface) {
    BrowserInterface.automatic => window.width >= 1000 && window.height >= 600,
    BrowserInterface.desktop => true,
    BrowserInterface.phone => false,
  };

  Future<void> setBrowserInterface(BrowserInterface value) {
    browserInterface = value;
    notifyListeners();
    return _persistEasy(
      (prefs) => prefs.setString('browser_interface', value.name),
    );
  }

  Future<void> setDesktopDesign(bool value) {
    desktopDesign = value;
    notifyListeners();
    return _persistEasy((prefs) => prefs.setBool('desktop_design', value));
  }

  /// Hauptansicht wechselt zum Ausgang, den das Gerät als aktiv meldet
  /// (z. B. beim Einstecken eines Kopfhörers). Wie im Original: Standard an.
  bool autoSwitchOutput = true;
  bool volumeKeys = true;

  Future<void> setVolumeKeys(bool value) {
    volumeKeys = value;
    notifyListeners();
    return _persistEasy((prefs) => prefs.setBool('volume_keys', value));
  }

  bool _eqLibraryEnabled = false;

  /// An nur, wenn die Bibliothek in diesem Build enthalten ist.
  bool get eqLibraryEnabled => eqLibraryAvailable && _eqLibraryEnabled;
  set eqLibraryEnabled(bool value) => _eqLibraryEnabled = value;

  Future<void> setEqLibraryEnabled(bool value) {
    _eqLibraryEnabled = value;
    notifyListeners();
    return _persistEasy((prefs) => prefs.setBool('eq_library_enabled', value));
  }

  bool updateCheck = true;
  DateTime? lastUpdateCheck;
  String? skippedUpdateVersion;
  String? availableUpdateVersion;
  String? availableUpdateUrl;

  Future<void> setUpdateCheck(bool value) {
    updateCheck = value;
    notifyListeners();
    return _persistEasy((prefs) => prefs.setBool('update_check', value));
  }

  Future<void> saveUpdateState(
    DateTime? last,
    String? skipped, {
    String? version,
    String? url,
  }) {
    availableUpdateVersion = version;
    availableUpdateUrl = url;
    lastUpdateCheck = last;
    skippedUpdateVersion = skipped;
    return _persistEasy((prefs) async {
      if (last != null) {
        await prefs.setString('last_update_check', last.toIso8601String());
      }
      if (skipped != null) {
        await prefs.setString('skipped_update_version', skipped);
      }
      if (version != null && url != null) {
        await prefs.setString('available_update_version', version);
        await prefs.setString('available_update_url', url);
      } else {
        await prefs.remove('available_update_version');
        await prefs.remove('available_update_url');
      }
      return true;
    });
  }

  /// Status-Seite: Lautstärke als Ausgangspegel in dBu statt dBFS.
  bool statusInDbu = false;

  /// EQ-Seiten dürfen durch Drehen automatisch ins Vollbild wechseln.
  bool autoFullscreenEq = true;

  bool linuxLandscapeExtra = true;

  Future<void> setLinuxLandscapeExtra(bool value) {
    linuxLandscapeExtra = value;
    notifyListeners();
    return _persistEasy(
      (prefs) => prefs.setBool('linux_landscape_extra', value),
    );
  }

  /// Linux layout option: Compact uses the phone layout, even in wide windows.
  bool linuxCompact = false;
  int linuxAnalyzerFps = 30;

  Future<void> setLinuxAnalyzerFps(int value) async {
    if (value != 30 && value != 60) return;
    linuxAnalyzerFps = value;
    await _persistEasy((prefs) => prefs.setInt('linux_analyzer_fps', value));
    notifyListeners();
  }

  Future<void> setLinuxCompact(bool value) {
    linuxCompact = value;
    notifyListeners();
    return _persistEasy((prefs) => prefs.setBool('linux_compact', value));
  }

  TabletExtraContent tabletExtraContent = TabletExtraContent.eq;

  Future<void> setTabletExtraContent(TabletExtraContent content) {
    tabletExtraContent = content;
    notifyListeners();
    return _persistEasy(
      (prefs) => prefs.setString('tablet_extra_content', content.name),
    );
  }

  final Map<MainViewControl, EasyTileColor> _mainViewColors = {};

  /// Standardfarben der Hauptansicht (untere Knopfreihen getönt); alles
  /// andere Graphit. Eigene Wahl des Nutzers (auch Graphit) hat Vorrang.
  static const defaultMainViewColors = {
    MainViewControl.mute: EasyTileColor.red,
    MainViewControl.dim: EasyTileColor.rose,
    MainViewControl.loudness: EasyTileColor.olive,
    MainViewControl.crossfeed: EasyTileColor.olive,
    MainViewControl.recall: EasyTileColor.petrol,
    MainViewControl.source: EasyTileColor.green,
    MainViewControl.eq: EasyTileColor.violet,
    MainViewControl.limit: EasyTileColor.copper,
    MainViewControl.settings: EasyTileColor.blue,
  };

  EasyTileColor mainViewColor(MainViewControl id) =>
      _mainViewColors[id] ??
      defaultMainViewColors[id] ??
      EasyTileColor.graphite;

  Future<void> setMainViewColor(MainViewControl id, EasyTileColor color) {
    if (color == (defaultMainViewColors[id] ?? EasyTileColor.graphite)) {
      _mainViewColors.remove(id);
    } else {
      _mainViewColors[id] = color;
    }
    return _saveMainViewColors();
  }

  Future<void> resetMainViewColors() {
    _mainViewColors.clear();
    return _saveMainViewColors();
  }

  Future<void> _saveMainViewColors() {
    final stored = jsonEncode({
      for (final entry in _mainViewColors.entries)
        entry.key.name: entry.value.name,
    });
    notifyListeners();
    return _persistEasy((prefs) => prefs.setString('main_view_colors', stored));
  }

  bool easyMode = false;
  bool showAnalyzer = false;
  AnalyzerBandResolution analyzerBandResolution = AnalyzerBandResolution.third;

  final Map<String, bool> _daFilterSdLd = {};
  final Map<String, int> _daFilterProbePending = {};
  Future<void>? _daFilterLoad;
  Future<void>? _daFilterWrites;

  bool? daFilterSdLd(String? serial) => _daFilterSdLd[serial];
  int? daFilterProbePending(String serial) => _daFilterProbePending[serial];

  Future<void> loadDaFilterSettings() =>
      _daFilterLoad ??= _loadDaFilterSettings();

  Future<void> _loadDaFilterSettings() async {
    final prefs = await _preferences();
    _daFilterSdLd.clear();
    _daFilterProbePending.clear();
    for (final key in ['da_filter_sd_ld', 'da_filter_probe_pending']) {
      try {
        final stored = jsonDecode(prefs.getString(key) ?? '{}');
        if (stored is! Map) continue;
        for (final entry in stored.entries) {
          if (entry.key is! String || (entry.key as String).isEmpty) continue;
          final serial = entry.key as String, value = entry.value;
          if (key == 'da_filter_sd_ld' && value is bool) {
            _daFilterSdLd[serial] = value;
          } else if (key == 'da_filter_probe_pending' &&
              value is int &&
              value >= 0 &&
              value <= 5) {
            _daFilterProbePending[serial] = value;
          }
        }
      } on FormatException {
        // Beschädigte Einträge gelten als unbekannt.
      }
    }
  }

  Future<void> setDaFilterSdLd(String serial, bool available) =>
      _persistDaFilter('da_filter_sd_ld', _daFilterSdLd, serial, available);

  Future<void> setDaFilterProbePending(String serial, int? original) =>
      _persistDaFilter(
        'da_filter_probe_pending',
        _daFilterProbePending,
        serial,
        original,
      );

  Future<void> _persistDaFilter<T>(
    String key,
    Map<String, T> values,
    String serial,
    T? value,
  ) {
    Future<void> persist() async {
      await loadDaFilterSettings();
      final next = Map<String, T>.of(values);
      if (value == null) {
        next.remove(serial);
      } else {
        next[serial] = value;
      }
      final prefs = await _preferences();
      if (!await prefs.setString(key, jsonEncode(next))) {
        throw StateError('DA filter probe could not be saved');
      }
      values.clear();
      values.addAll(next);
      notifyListeners();
    }

    final pending =
        _daFilterWrites?.then(
          (_) => persist(),
          onError: (Object _, StackTrace _) => persist(),
        ) ??
        persist();
    _daFilterWrites = pending;
    return pending.whenComplete(() {
      if (identical(_daFilterWrites, pending)) _daFilterWrites = null;
    });
  }

  final Map<String, bool> _analyzerCalibrationAnswers = {};
  final Set<String> _analyzerCalibrationPrompts = {};
  bool claimAnalyzerCalibrationPrompt(String key) =>
      !_analyzerCalibrationAnswers.containsKey(key) &&
      _analyzerCalibrationPrompts.add(key);
  void releaseAnalyzerCalibrationPrompt(String key) =>
      _analyzerCalibrationPrompts.remove(key);
  Future<void> answerAnalyzerCalibrationPrompt(
    String key,
    bool accepted,
  ) async {
    _analyzerCalibrationAnswers[key] = accepted;
    try {
      final prefs = await _preferences();
      if (!await prefs.setString(
        'analyzer_calibration_answers',
        jsonEncode(_analyzerCalibrationAnswers),
      )) {
        throw StateError('Calibration answer could not be saved');
      }
    } catch (_) {
      _analyzerCalibrationAnswers.remove(key);
      rethrow;
    }
  }

  final Map<String, double> _analyzerCalibrations = {};
  Future<void>? _calibrationWrites;
  double analyzerCalibration(String? key) => _analyzerCalibrations[key] ?? 0;

  Future<void> setAnalyzerCalibration(String key, double offset) {
    if (!offset.isFinite || offset < -40 || offset > 40) {
      throw ArgumentError.value(offset, 'offset');
    }
    Future<void> persist() async {
      final next = Map<String, double>.of(_analyzerCalibrations);
      if (offset == 0) {
        next.remove(key);
      } else {
        next[key] = (offset * 10).round() / 10;
      }
      final prefs = await _preferences();
      if (!await prefs.setString('analyzer_calibrations', jsonEncode(next))) {
        throw StateError('Calibration could not be saved');
      }
      _analyzerCalibrations.clear();
      _analyzerCalibrations.addAll(next);
      notifyListeners();
    }

    // A failed write is reported to its caller and does not block later writes.
    final pending =
        _calibrationWrites?.then(
          (_) => persist(),
          onError: (Object _, StackTrace _) => persist(),
        ) ??
        persist();
    _calibrationWrites = pending;
    return pending.whenComplete(() {
      if (identical(_calibrationWrites, pending)) _calibrationWrites = null;
    });
  }

  Future<void> setAnalyzerBandResolution(AnalyzerBandResolution value) {
    analyzerBandResolution = value;
    notifyListeners();
    return _persistEasy(
      (prefs) =>
          prefs.setInt('analyzer_bands_per_octave', value.bandsPerOctave),
    );
  }

  /// Überleben das Neuaufbauen der Anzeige, z. B. beim Drehen des Tablets.
  /// Ohne notifyListeners: Nur der AnalyzerController liest sie beim Erzeugen.
  bool analyzerBars = true; // Erststart: Balken
  bool analyzerPeakHold = true;
  bool analyzerPlayerOnTap = false;
  AnalyzerMainView analyzerMainView = AnalyzerMainView.both;

  Future<void> setAnalyzerMainView(AnalyzerMainView value) {
    analyzerMainView = value;
    notifyListeners();
    return _persistEasy(
      (prefs) => prefs.setString('analyzer_main_view', value.name),
    );
  }

  Future<void> setAnalyzerPlayerOnTap(bool value) {
    analyzerPlayerOnTap = value;
    notifyListeners();
    return _persistEasy(
      (prefs) => prefs.setBool('analyzer_player_on_tap', value),
    );
  }

  /// Zero means infinite hold; the previous fixed duration was one second.
  static const analyzerPeakHoldOptions = [1, 2, 3, 5, 10, 0];
  int analyzerPeakHoldSeconds = 1;

  Future<void> setAnalyzerPeakHoldSeconds(int value) {
    if (!analyzerPeakHoldOptions.contains(value)) return Future.value();
    analyzerPeakHoldSeconds = value;
    notifyListeners();
    return _persistEasy(
      (prefs) => prefs.setInt('analyzer_peak_hold_seconds', value),
    );
  }

  /// Zero keeps a clip indication until the user resets it.
  static const analyzerClipHoldOptions = [0, 2, 5, 10];
  int analyzerClipHoldSeconds = 0;

  Future<void> setAnalyzerClipHoldSeconds(int value) {
    if (!analyzerClipHoldOptions.contains(value)) return Future.value();
    analyzerClipHoldSeconds = value;
    notifyListeners();
    return _persistEasy(
      (prefs) => prefs.setInt('analyzer_clip_hold_seconds', value),
    );
  }

  AnalyzerBallistics analyzerBallistics = AnalyzerBallistics.medium;

  Future<void> setAnalyzerBars(bool value) {
    analyzerBars = value;
    return _persistEasy((prefs) => prefs.setBool('analyzer_bars', value));
  }

  Future<void> setAnalyzerPeakHold(bool value) {
    analyzerPeakHold = value;
    return _persistEasy((prefs) => prefs.setBool('analyzer_peak_hold', value));
  }

  Future<void> setAnalyzerBallistics(AnalyzerBallistics value) {
    analyzerBallistics = value;
    return _persistEasy(
      (prefs) => prefs.setString('analyzer_ballistics', value.name),
    );
  }

  /// -1 follows the device's Meter-Farbe parameter; 0–5 use its palette.
  int analyzerColor = -1;

  /// Farbe der Peak-Hold-Marken: -1 = aufgehellte Analyzer-Farbe, 0–5 Palette.
  int analyzerPeakColor = -1;
  int analyzerRange = 80;
  bool analyzerLoopbackConfirmed = false;

  /// 0 follows the active output; otherwise an output address (3/6/9).
  int analyzerLoopbackOutput = 0;
  int analyzerLoopbackTap = 0;
  bool analyzerRoutingConfigured = false;

  Future<void> setAnalyzerRouting({required int output, required int tap}) {
    analyzerRoutingConfigured = true;
    analyzerLoopbackOutput = output;
    analyzerLoopbackTap = tap;
    notifyListeners();
    return _persistEasy((prefs) async {
      await prefs.setInt('analyzer_loopback_output', output);
      return prefs.setInt('analyzer_loopback_tap', tap);
    });
  }

  Future<void> setAnalyzerColor(int value) {
    analyzerColor = value;
    notifyListeners();
    return _persistEasy((prefs) => prefs.setInt('analyzer_color', value));
  }

  Future<void> setAnalyzerPeakColor(int value) {
    analyzerPeakColor = value;
    notifyListeners();
    return _persistEasy((prefs) => prefs.setInt('analyzer_peak_color', value));
  }

  Future<void> setAnalyzerRange(int value) {
    analyzerRange = value;
    notifyListeners();
    return _persistEasy((prefs) => prefs.setInt('analyzer_range', value));
  }

  Future<void> confirmAnalyzerLoopback() {
    analyzerLoopbackConfirmed = true;
    return _persistEasy(
      (prefs) => prefs.setBool('analyzer_loopback_confirmed', true),
    );
  }

  HeaderContent get headerContent {
    final content = headerContentFromLegacy(
      showPlayer,
      showStatus,
      showAnalyzer,
    );
    return kIsWeb &&
            (content == HeaderContent.player ||
                content == HeaderContent.analyzer)
        ? HeaderContent.status
        : content;
  }

  Future<void> setHeaderContent(HeaderContent content) {
    showAnalyzer = content == HeaderContent.analyzer;
    showPlayer = content == HeaderContent.player;
    showStatus =
        content == HeaderContent.player || content == HeaderContent.status;
    notifyListeners();
    return _persistEasy((prefs) async {
      await prefs.setBool('show_player', showPlayer);
      await prefs.setBool('show_status', showStatus);
      return prefs.setBool('show_analyzer', showAnalyzer);
    });
  }

  bool showPlayer = true;
  bool showStatus = true;
  final Map<Adi2Variant, EasySlots> _easySlots = {};
  Future<void>? _easyWrites;

  EasySlots easySlots(Adi2Variant variant) =>
      _easySlots[variant] ?? EasySlots.defaults(variant);

  EasyLayout easyLayout(Adi2Variant variant) {
    final slots = easySlots(variant);
    return slots.layouts[slots.active] ?? EasyLayout.defaults(variant);
  }

  Future<void> _setEasySlots(Adi2Variant variant, EasySlots slots) {
    _easySlots[variant] = slots;
    final json = slots.encode();
    notifyListeners();
    return _persistEasy(
      (prefs) => prefs.setString('easy_slots_${variant.name}', json),
    );
  }

  Future<void> saveEasySlot(
    Adi2Variant variant,
    int index,
    EasyLayout layout, {
    String? name,
  }) => _setEasySlots(
    variant,
    easySlots(variant).save(index, layout, name: name),
  );

  Future<void> activateEasySlot(Adi2Variant variant, int index) =>
      _setEasySlots(variant, easySlots(variant).activate(index));

  Future<void> clearEasySlot(Adi2Variant variant, int index) =>
      _setEasySlots(variant, easySlots(variant).clear(index));

  Future<void> setShowPlayer(bool on) {
    showAnalyzer = false;
    showPlayer = on;
    notifyListeners();
    return _persistEasy((prefs) async {
      await prefs.setBool('show_analyzer', false);
      return prefs.setBool('show_player', on);
    });
  }

  Future<void> setShowStatus(bool on) {
    showAnalyzer = false;
    showStatus = on;
    notifyListeners();
    return _persistEasy((prefs) async {
      await prefs.setBool('show_analyzer', false);
      return prefs.setBool('show_status', on);
    });
  }

  Future<void> setEasyMode(bool on) {
    easyMode = on;
    notifyListeners();
    return _persistEasy((prefs) => prefs.setBool('easy_mode', on));
  }

  Future<void> setEasyLayout(Adi2Variant variant, EasyLayout layout) {
    final slots = easySlots(variant);
    return saveEasySlot(
      variant,
      slots.active,
      layout,
      name: slots.names[slots.active],
    );
  }

  Future<void> _persistEasy(Future<bool> Function(SharedPreferences) write) {
    Future<void> persist() async {
      try {
        await write(await _preferences());
      } catch (_) {}
    }

    final pending = _easyWrites?.then((_) => persist()) ?? persist();
    _easyWrites = pending;
    return pending.whenComplete(() {
      if (identical(_easyWrites, pending)) _easyWrites = null;
    });
  }

  int analyzerPreferencesRevision = 0;

  Future<void> load({bool reload = false}) async {
    try {
      if (reload) await (await _preferences()).reload();
      _daFilterLoad = null;
      await loadDaFilterSettings();
      final prefs = await _preferences();
      _analyzerCalibrationAnswers.clear();
      try {
        final answers = jsonDecode(
          prefs.getString('analyzer_calibration_answers') ?? '{}',
        );
        if (answers is Map) {
          for (final entry in answers.entries) {
            if (entry.key is String && entry.value is bool) {
              _analyzerCalibrationAnswers[entry.key as String] =
                  entry.value as bool;
            }
          }
        }
      } on FormatException {
        // A corrupt answer must not suppress first use for another device.
      }
      _analyzerCalibrationPrompts.clear();
      _analyzerCalibrations.clear();
      try {
        final stored = jsonDecode(
          prefs.getString('analyzer_calibrations') ?? '{}',
        );
        if (stored is Map) {
          for (final entry in stored.entries) {
            final value = entry.value;
            if (entry.key is String &&
                value is num &&
                value.isFinite &&
                value >= -40 &&
                value <= 40) {
              _analyzerCalibrations[entry.key as String] =
                  (value * 10).round() / 10;
            }
          }
        }
      } on FormatException {
        // An unreadable calibration never leaks into another combination.
      }
      linuxLandscapeExtra = prefs.getBool('linux_landscape_extra') ?? true;
      linuxCompact = prefs.getBool('linux_compact') ?? false;
      desktopDesign = prefs.getBool('desktop_design') ?? true;
      browserInterface =
          BrowserInterface.values
              .where(
                (value) => value.name == prefs.getString('browser_interface'),
              )
              .firstOrNull ??
          BrowserInterface.automatic;
      linuxAnalyzerFps = prefs.getInt('linux_analyzer_fps') == 60 ? 60 : 30;
      tabletExtraContent =
          TabletExtraContent.values
              .where(
                (content) =>
                    content.name == prefs.getString('tablet_extra_content'),
              )
              .firstOrNull ??
          TabletExtraContent.eq;
      safetyNoticeAccepted = prefs.getInt('safety_notice_version') ?? 0;
      _eqFavorites
        ..clear()
        ..addAll(prefs.getStringList('eq_favorites') ?? []);
      _eqLibraryEnabled = prefs.getBool('eq_library_enabled') ?? false;
      updateCheck = prefs.getBool('update_check') ?? true;
      lastUpdateCheck = DateTime.tryParse(
        prefs.getString('last_update_check') ?? '',
      );
      skippedUpdateVersion = prefs.getString('skipped_update_version');
      availableUpdateVersion = prefs.getString('available_update_version');
      availableUpdateUrl = prefs.getString('available_update_url');
      _mainViewColors.clear();
      try {
        final stored = jsonDecode(prefs.getString('main_view_colors') ?? '{}');
        if (stored is Map) {
          for (final id in MainViewControl.values) {
            final color = EasyTileColor.values
                .where((color) => color.name == stored[id.name])
                .firstOrNull;
            if (color != null) _mainViewColors[id] = color;
          }
        }
      } on FormatException {
        // Invalid color data falls back to the original appearance.
      }
      easyMode = prefs.getBool('easy_mode') ?? false;
      _easySlots.clear();
      for (final variant in Adi2Variant.values) {
        final stored = prefs.getString('easy_slots_${variant.name}');
        final legacy = prefs.getString('easy_layout_${variant.name}');
        if (stored != null) {
          final slots = EasySlots.decode(stored, variant);
          _easySlots[variant] = slots;
          if (slots.encode() != stored) {
            await prefs.setString('easy_slots_${variant.name}', slots.encode());
          }
        } else if (legacy != null) {
          final slots = EasySlots(
            layouts: [EasyLayout.decode(legacy, variant), null, null, null],
          );
          _easySlots[variant] = slots;
          await prefs.setString('easy_slots_${variant.name}', slots.encode());
        }
      }
      // Wählbar sind 1/3 und 1/6 Oktave; 1/12 bleibt intern (Diagnose).
      analyzerBandResolution = prefs.getInt('analyzer_bands_per_octave') == 6
          ? AnalyzerBandResolution.sixth
          : AnalyzerBandResolution.third;
      if (prefs.getInt('analyzer_bands_per_octave') !=
          analyzerBandResolution.bandsPerOctave) {
        await prefs.setInt(
          'analyzer_bands_per_octave',
          analyzerBandResolution.bandsPerOctave,
        );
      }
      analyzerBars = prefs.getBool('analyzer_bars') ?? true;
      analyzerPeakHold = prefs.getBool('analyzer_peak_hold') ?? true;
      analyzerPlayerOnTap = prefs.getBool('analyzer_player_on_tap') ?? false;
      analyzerMainView = AnalyzerMainView.values.firstWhere(
        (value) => value.name == prefs.getString('analyzer_main_view'),
        orElse: () => AnalyzerMainView.both,
      );
      analyzerPeakHoldSeconds = prefs.getInt('analyzer_peak_hold_seconds') ?? 1;
      if (!analyzerPeakHoldOptions.contains(analyzerPeakHoldSeconds)) {
        analyzerPeakHoldSeconds = 1;
      }
      analyzerClipHoldSeconds = prefs.getInt('analyzer_clip_hold_seconds') ?? 0;
      if (!analyzerClipHoldOptions.contains(analyzerClipHoldSeconds)) {
        analyzerClipHoldSeconds = 0;
      }
      // Legacy 'rme' and unknown values use the new medium default.
      analyzerBallistics =
          AnalyzerBallistics.values
              .where((b) => b.name == prefs.getString('analyzer_ballistics'))
              .firstOrNull ??
          AnalyzerBallistics.medium;
      analyzerColor = prefs.getInt('analyzer_color') ?? -1;
      if (analyzerColor < -1 || analyzerColor > 5) analyzerColor = -1;
      analyzerPeakColor = prefs.getInt('analyzer_peak_color') ?? -1;
      if (analyzerPeakColor < -1 || analyzerPeakColor > 5) {
        analyzerPeakColor = -1;
      }
      analyzerRange = prefs.getInt('analyzer_range') ?? 80;
      if (![60, 80, 100].contains(analyzerRange)) analyzerRange = 80;
      analyzerLoopbackConfirmed =
          prefs.getBool('analyzer_loopback_confirmed') ?? false;
      analyzerLoopbackOutput = prefs.getInt('analyzer_loopback_output') ?? 0;
      if (![0, 3, 6, 9].contains(analyzerLoopbackOutput)) {
        analyzerLoopbackOutput = 0;
      }
      analyzerLoopbackTap = prefs.getInt('analyzer_loopback_tap') ?? 0;
      analyzerRoutingConfigured = prefs.containsKey('analyzer_loopback_tap');
      if (analyzerLoopbackTap < 0 || analyzerLoopbackTap > 3) {
        analyzerLoopbackTap = 0;
      }
      // Erststart: Analyzer unter der Kopfzeile, damit er sofort sichtbar ist.
      showAnalyzer =
          prefs.getBool('show_analyzer') ??
          !(prefs.containsKey('show_player') ||
              prefs.containsKey('show_status'));
      showPlayer = prefs.getBool('show_player') ?? true;
      showStatus = prefs.getBool('show_status') ?? true;
      autoSwitchOutput = prefs.getBool('auto_switch_output') ?? true;
      volumeKeys = prefs.getBool('volume_keys') ?? true;
      statusInDbu = prefs.getBool('status_in_dbu') ?? false;
      autoFullscreenEq = prefs.getBool('auto_fullscreen_eq') ?? true;
    } catch (_) {}
    if (reload) analyzerPreferencesRevision++;
    notifyListeners();
  }

  Future<void> setAutoSwitchOutput(bool on) async {
    autoSwitchOutput = on;
    notifyListeners();
    try {
      final prefs = await _preferences();
      await prefs.setBool('auto_switch_output', on);
    } catch (_) {}
  }

  Future<void> setStatusInDbu(bool on) async {
    statusInDbu = on;
    notifyListeners();
    try {
      final prefs = await _preferences();
      await prefs.setBool('status_in_dbu', on);
    } catch (_) {}
  }

  Future<void> setAutoFullscreenEq(bool on) async {
    autoFullscreenEq = on;
    notifyListeners();
    try {
      final prefs = await _preferences();
      await prefs.setBool('auto_fullscreen_eq', on);
    } catch (_) {}
  }
}
