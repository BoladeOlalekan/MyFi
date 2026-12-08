import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../core/utils/formatters.dart';
import '../domain/entities/alert_settings.dart';
import '../domain/entities/battery_info.dart';
import '../domain/entities/data_balance.dart';
import '../domain/entities/mifi_profile.dart';
import '../domain/entities/mifi_status.dart';

/// Alert types emitted by [ThresholdAlertEvaluator].
enum ThresholdAlertKind {
  batteryWarning,
  batteryCritical,
  batteryFullCharge,
  lowDataBalance,
}

class ThresholdAlertEvent {
  const ThresholdAlertEvent({
    required this.kind,
    required this.title,
    required this.body,
  });

  final ThresholdAlertKind kind;
  final String title;
  final String body;
}

/// Pure, stateful alert deduplicator (FR-05).
///
/// Guarantees each threshold alert fires at most once per discharge, charge,
/// or data top-up cycle, preventing notification spam during background polling.
class ThresholdAlertEvaluator {
  bool _lowWarningFired = false;
  bool _criticalFired = false;
  bool _fullChargeFired = false;
  bool _lowDataFired = false;

  /// Evaluates a fresh [MiFiStatus] against [preferences] and returns any new alerts to fire.
  List<ThresholdAlertEvent> evaluateStatus({
    required MiFiProfile profile,
    required MiFiStatus status,
    required AppPreferences preferences,
  }) {
    final events = <ThresholdAlertEvent>[];
    final pct = status.battery.percentage;
    final state = status.battery.chargingState;

    // Reset discharging alerts when charging or recovered past hysteresis band
    if (state.isChargingOrFull) {
      _lowWarningFired = false;
      _criticalFired = false;
    } else {
      if (pct > preferences.lowBatteryWarningThreshold + 5) {
        _lowWarningFired = false;
      }
      if (pct > preferences.criticalBatteryThreshold + 5) {
        _criticalFired = false;
      }
    }

    // Reset full-charge alert once unplugged or below 95%
    if (!state.isChargingOrFull || pct < 95) {
      _fullChargeFired = false;
    }

    // Critical battery check takes precedence over warning threshold
    if (preferences.lowBatteryAlertsEnabled &&
        state == BatteryChargingState.discharging) {
      if (pct <= preferences.criticalBatteryThreshold && !_criticalFired) {
        _criticalFired = true;
        _lowWarningFired = true; // Suppress duplicate warning below critical
        events.add(
          ThresholdAlertEvent(
            kind: ThresholdAlertKind.batteryCritical,
            title: '${profile.name}: Critical Battery ($pct%)',
            body: 'Plug in your MiFi now to avoid losing connection.',
          ),
        );
      } else if (pct <= preferences.lowBatteryWarningThreshold &&
          !_lowWarningFired) {
        _lowWarningFired = true;
        events.add(
          ThresholdAlertEvent(
            kind: ThresholdAlertKind.batteryWarning,
            title: '${profile.name}: Low Battery ($pct%)',
            body: 'MiFi battery dropped below ${preferences.lowBatteryWarningThreshold}%.',
          ),
        );
      }
    }

    // Full charge protection alert (prevents battery swelling/overcharging)
    if (preferences.fullChargeAlertEnabled &&
        state.isChargingOrFull &&
        pct >= 100 &&
        !_fullChargeFired) {
      _fullChargeFired = true;
      events.add(
        ThresholdAlertEvent(
          kind: ThresholdAlertKind.batteryFullCharge,
          title: '${profile.name}: Fully Charged (100%)',
          body: 'Unplug charger to protect MiFi battery health.',
        ),
      );
    }

    return events;
  }

  /// Evaluates a carrier [DataBalance] snapshot against low-data threshold.
  ThresholdAlertEvent? evaluateBalance({
    required MiFiProfile profile,
    required DataBalance balance,
    required AppPreferences preferences,
  }) {
    final mainMb = balance.mainDataMb;
    if (!preferences.lowDataAlertEnabled || mainMb == null) return null;

    if (mainMb > preferences.lowDataThresholdMb * 1.15) {
      _lowDataFired = false;
      return null;
    }

    if (mainMb <= preferences.lowDataThresholdMb && !_lowDataFired) {
      _lowDataFired = true;
      return ThresholdAlertEvent(
        kind: ThresholdAlertKind.lowDataBalance,
        title: '${profile.carrier.displayName} Data Low (${TelemetryFormatters.formatDataMb(mainMb)})',
        body:
            'Remaining balance on ${profile.name} is below ${TelemetryFormatters.formatDataMb(preferences.lowDataThresholdMb)}.',
      );
    }

    return null;
  }

  void resetAll() {
    _lowWarningFired = false;
    _criticalFired = false;
    _fullChargeFired = false;
    _lowDataFired = false;
  }
}

/// High-priority local alert notification manager built on `flutter_local_notifications`.
class NotificationService {
  NotificationService({
    FlutterLocalNotificationsPlugin? plugin,
    ThresholdAlertEvaluator? evaluator,
  })  : _plugin = plugin ?? FlutterLocalNotificationsPlugin(),
        _evaluator = evaluator ?? ThresholdAlertEvaluator();

  static const _alertChannelId = 'mymifi_threshold_alerts';
  static const _alertChannelName = 'MiFi Threshold Alerts';
  static const _alertChannelDesc =
      'Low battery, full charge protection, and low carrier data alerts.';

  final FlutterLocalNotificationsPlugin _plugin;
  final ThresholdAlertEvaluator _evaluator;
  bool _initialized = false;

  ThresholdAlertEvaluator get evaluator => _evaluator;

  Future<void> initialize() async {
    if (_initialized || kIsWeb) return;
    try {
      const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
      const initSettings = InitializationSettings(android: androidInit);
      await _plugin.initialize(initSettings);

      const channel = AndroidNotificationChannel(
        _alertChannelId,
        _alertChannelName,
        description: _alertChannelDesc,
        importance: Importance.high,
      );

      await _plugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.createNotificationChannel(channel);

      _initialized = true;
    } catch (_) {
      // Safely ignore in headless unit/widget test environments without platform channels
    }
  }

  Future<void> processStatusAlerts({
    required MiFiProfile profile,
    required MiFiStatus status,
    required AppPreferences preferences,
  }) async {
    final alerts = _evaluator.evaluateStatus(
      profile: profile,
      status: status,
      preferences: preferences,
    );
    for (final alert in alerts) {
      await showAlert(alert);
    }
  }

  Future<void> processBalanceAlert({
    required MiFiProfile profile,
    required DataBalance balance,
    required AppPreferences preferences,
  }) async {
    final alert = _evaluator.evaluateBalance(
      profile: profile,
      balance: balance,
      preferences: preferences,
    );
    if (alert != null) {
      await showAlert(alert);
    }
  }

  Future<void> showAlert(ThresholdAlertEvent event) async {
    if (!_initialized) {
      await initialize();
    }
    if (!_initialized) return;

    final id = switch (event.kind) {
      ThresholdAlertKind.batteryWarning => 1001,
      ThresholdAlertKind.batteryCritical => 1002,
      ThresholdAlertKind.batteryFullCharge => 1003,
      ThresholdAlertKind.lowDataBalance => 1004,
    };

    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        _alertChannelId,
        _alertChannelName,
        channelDescription: _alertChannelDesc,
        importance: Importance.high,
        priority: Priority.high,
      ),
    );

    try {
      await _plugin.show(id, event.title, event.body, details);
    } catch (_) {}
  }
}
