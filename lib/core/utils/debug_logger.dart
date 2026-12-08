import 'dart:developer' as dev;

import 'package:flutter/foundation.dart';

import 'formatters.dart';

/// Structured redacted logger for live USB-debugging and in-app Diagnostics.
///
/// Captures a bounded ring buffer of the latest 120 redacted events so they are
/// visible in both the USB debug console (`flutter run` / `adb logcat -s flutter`)
/// and the in-app Diagnostics Console.
class MyFiLog {
  const MyFiLog._();

  static final List<String> _buffer = [];
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static List<String> get recentLines => List.unmodifiable(_buffer);

  static void clear() {
    _buffer.clear();
    revision.value++;
  }

  static void d(String tag, String message) {
    final safe = TelemetryFormatters.redactSensitiveText(message);
    final now = DateTime.now();
    final ts =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    final line = '[$ts][MyFi][$tag] $safe';

    _buffer.insert(0, line);
    if (_buffer.length > 120) {
      _buffer.removeLast();
    }
    revision.value++;

    if (kDebugMode) {
      debugPrint(line);
      dev.log(safe, name: 'MyFi.$tag');
    }
  }
}
