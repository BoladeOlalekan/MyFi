import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../core/constants/network_constants.dart';
import '../core/network/gateway_detector.dart';
import '../core/utils/formatters.dart';
import '../data/drivers/driver_detector.dart';
import '../domain/entities/battery_info.dart';
import '../domain/entities/data_balance.dart';
import '../domain/entities/mifi_profile.dart';
import '../domain/entities/mifi_status.dart';

/// Top-level background isolate entrypoint required by `flutter_foreground_task`.
@pragma('vm:entry-point')
void startMiFiMonitorCallback() {
  FlutterForegroundTask.setTaskHandler(MiFiMonitorTaskHandler());
}

/// Formats the compact persistent Android status-bar notification (FR-04).
///
/// Example: `MTN MiFi • 64% (Charging) • 4G • 12.40 GB left`
({String title, String body}) formatOngoingNotification({
  required MiFiProfile profile,
  MiFiStatus? status,
  DataBalance? balance,
  bool isOffline = false,
}) {
  if (isOffline) {
    return (
      title: '${profile.name} • Paused',
      body: 'Not connected to ${profile.ssid}',
    );
  }

  if (status == null) {
    return (
      title: profile.name,
      body: 'Polling ${profile.gatewayIp}...',
    );
  }

  final powerPart = switch (status.battery.chargingState) {
    BatteryChargingState.noBattery => 'AC Power',
    BatteryChargingState.charging => '${status.battery.percentage}% (Charging)',
    BatteryChargingState.full => '${status.battery.percentage}% (Full)',
    _ => '${status.battery.percentage}%',
  };
  final net = status.signal.networkGeneration.badgeLabel;
  final dataPart = balance?.mainDataMb != null
      ? ' • ${TelemetryFormatters.formatDataMb(balance!.mainDataMb!)} left'
      : '';

  final title = '${profile.name} • $powerPart • $net$dataPart';
  final clients = status.connectedClientsCount == 1
      ? '1 device'
      : '${status.connectedClientsCount} devices';
  final sessionUsed = TelemetryFormatters.formatBytes(status.sessionTotalBytes);
  final body = '$clients connected • Session $sessionUsed';

  return (title: title, body: body);
}

/// Computes bounded exponential backoff interval when gateway is unreachable (NFR-02).
Duration computePollingBackoff({
  required int baseIntervalSeconds,
  required int consecutiveFailures,
}) {
  if (consecutiveFailures <= 0) {
    return Duration(seconds: baseIntervalSeconds);
  }
  final multiplier = 1 << consecutiveFailures.clamp(0, 4);
  final candidate = Duration(seconds: baseIntervalSeconds * multiplier);
  if (candidate > NetworkConstants.maxBackoffDuration) {
    return NetworkConstants.maxBackoffDuration;
  }
  return candidate;
}

/// Background isolate [TaskHandler] polling the active MiFi router over LAN.
///
/// Runs as an Android `connectedDevice` foreground service (never `dataSync`),
/// enforces exponential backoff on gateway timeouts, auto-pauses when the phone
/// leaves the MiFi Wi-Fi SSID, and supports instant manual refresh via the
/// ongoing notification action button.
class MiFiMonitorTaskHandler extends TaskHandler {
  final DriverDetector _driverDetector = DriverDetector();
  final GatewayDetector _gatewayDetector = GatewayDetector();

  MiFiProfile? _activeProfile;
  String? _cachedDataLabel;
  int _baseIntervalSeconds = NetworkConstants.defaultPollingIntervalSeconds;
  int _consecutiveFailures = 0;
  DateTime? _nextAllowedPollAt;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    await _loadSavedConfig();
    await _pollOnce(force: true);
  }

  @override
  void onRepeatEvent(DateTime timestamp) {
    unawaited(_pollOnce(force: false));
  }

  @override
  void onReceiveData(Object data) {
    if (data is! Map) return;
    final command = data['command'] as String?;
    if (command == 'configure') {
      final profileMap = data['profile'];
      if (profileMap is Map) {
        _activeProfile =
            MiFiProfile.fromDbMap(Map<String, dynamic>.from(profileMap));
      }
      final interval = data['intervalSeconds'];
      if (interval is int && interval >= 15) {
        _baseIntervalSeconds = interval;
      }
      _cachedDataLabel = data['dataLeftLabel'] as String? ?? _cachedDataLabel;
      _consecutiveFailures = 0;
      _nextAllowedPollAt = null;
      unawaited(_pollOnce(force: true));
    } else if (command == 'refresh') {
      unawaited(_pollOnce(force: true));
    } else if (command == 'update_balance_label') {
      _cachedDataLabel = data['dataLeftLabel'] as String?;
    }
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id == ForegroundMonitorService.refreshActionId) {
      unawaited(_pollOnce(force: true));
      FlutterForegroundTask.sendDataToMain({'type': 'manual_refresh_requested'});
    }
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}

  Future<void> _loadSavedConfig() async {
    final raw = await FlutterForegroundTask.getData<String>(key: 'profile_id');
    final name =
        await FlutterForegroundTask.getData<String>(key: 'profile_name');
    final ssid =
        await FlutterForegroundTask.getData<String>(key: 'profile_ssid');
    final ip =
        await FlutterForegroundTask.getData<String>(key: 'profile_gateway');
    final driverKey =
        await FlutterForegroundTask.getData<String>(key: 'profile_driver');
    final interval =
        await FlutterForegroundTask.getData<int>(key: 'poll_interval_seconds');

    if (interval != null && interval >= 15) {
      _baseIntervalSeconds = interval;
    }

    if (raw != null && ip != null) {
      _activeProfile = MiFiProfile(
        id: raw,
        name: name ?? 'My MiFi',
        ssid: ssid ?? '',
        gatewayIp: ip,
        driverType: MiFiDriverType.fromStorageKey(driverKey),
        createdAt: DateTime.now(),
      );
    }
  }

  Future<void> _pollOnce({required bool force}) async {
    final profile = _activeProfile;
    if (profile == null) return;

    // Respect exponential backoff window when gateway is unreachable
    if (!force &&
        _nextAllowedPollAt != null &&
        DateTime.now().isBefore(_nextAllowedPollAt!)) {
      return;
    }

    // Auto-pause off-network check (FR-09)
    final net = await _gatewayDetector.getCurrentNetwork();
    final matchesSsid = net.isConnectedToWifi &&
        (net.ssid == null ||
            profile.ssid.isEmpty ||
            net.ssid!.toLowerCase() == profile.ssid.toLowerCase());

    if (!net.isConnectedToWifi || !matchesSsid) {
      FlutterForegroundTask.sendDataToMain({
        'type': 'off_network',
        'currentSsid': net.ssid,
      });
      await FlutterForegroundTask.updateService(
        notificationTitle: '${profile.name} • Paused',
        notificationText: 'Off MiFi Wi-Fi network',
      );
      return;
    }

    try {
      final driver = _driverDetector.getDriver(profile.driverType);
      final status = await driver.fetchStatus(profile.gatewayIp);
      _consecutiveFailures = 0;
      _nextAllowedPollAt = null;

      final dataSuffix =
          (_cachedDataLabel != null && _cachedDataLabel!.isNotEmpty)
              ? ' • $_cachedDataLabel left'
              : '';
      final chargeSuffix = switch (status.battery.chargingState) {
        BatteryChargingState.charging => ' (Charging)',
        BatteryChargingState.full => ' (Full)',
        _ => '',
      };
      final title =
          '${profile.name} • ${status.battery.percentage}%$chargeSuffix • ${status.signal.networkGeneration.badgeLabel}$dataSuffix';
      final body =
          '${status.connectedClientsCount} connected • Session ${TelemetryFormatters.formatBytes(status.sessionTotalBytes)}';

      await FlutterForegroundTask.updateService(
        notificationTitle: title,
        notificationText: body,
      );

      FlutterForegroundTask.sendDataToMain({
        'type': 'status_update',
        'status': status.toJson(),
      });
    } catch (_) {
      _consecutiveFailures++;
      final backoff = computePollingBackoff(
        baseIntervalSeconds: _baseIntervalSeconds,
        consecutiveFailures: _consecutiveFailures,
      );
      _nextAllowedPollAt = DateTime.now().add(backoff);

      FlutterForegroundTask.sendDataToMain({
        'type': 'poll_error',
        'consecutiveFailures': _consecutiveFailures,
        'nextRetrySeconds': backoff.inSeconds,
      });
    }
  }
}

/// Main-isolate coordinator for starting, updating, and stopping the Android
/// `connectedDevice` foreground service (`flutter_foreground_task`).
class ForegroundMonitorService {
  static const String refreshActionId = 'refresh';
  static const int _serviceNotificationId = 8842;

  bool _initialized = false;
  void Function(Object data)? _activeCallback;

  bool get _isSupportedPlatform => !kIsWeb && Platform.isAndroid;

  /// Must be called once at app startup before starting the service.
  void initialize({int pollingIntervalSeconds = 120}) {
    if (!_isSupportedPlatform || _initialized) return;

    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'mymifi_live_monitor',
        channelName: 'MiFi Live Telemetry',
        channelDescription:
            'Ongoing status bar telemetry for your connected MiFi router.',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
        showWhen: false,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction:
            ForegroundTaskEventAction.repeat(pollingIntervalSeconds * 1000),
        autoRunOnBoot: false, // Android 15+ FGS compliance
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: false,
        allowWifiLock: false,
      ),
    );
    _initialized = true;
  }

  void attachListener(void Function(Object data) listener) {
    if (!_isSupportedPlatform) return;
    if (_activeCallback != null) {
      FlutterForegroundTask.removeTaskDataCallback(_activeCallback!);
    }
    _activeCallback = listener;
    FlutterForegroundTask.addTaskDataCallback(listener);
  }

  void detachListener() {
    if (!_isSupportedPlatform || _activeCallback == null) return;
    FlutterForegroundTask.removeTaskDataCallback(_activeCallback!);
    _activeCallback = null;
  }

  Future<bool> isRunning() async {
    if (!_isSupportedPlatform) return false;
    try {
      return await FlutterForegroundTask.isRunningService;
    } catch (_) {
      return false;
    }
  }

  /// Starts or updates the ongoing `connectedDevice` foreground service.
  Future<void> startOrUpdate({
    required MiFiProfile profile,
    required int pollingIntervalSeconds,
    MiFiStatus? latestStatus,
    DataBalance? latestBalance,
  }) async {
    if (!_isSupportedPlatform) return;
    if (!_initialized) {
      initialize(pollingIntervalSeconds: pollingIntervalSeconds);
    }

    await FlutterForegroundTask.saveData(key: 'profile_id', value: profile.id);
    await FlutterForegroundTask.saveData(
      key: 'profile_name',
      value: profile.name,
    );
    await FlutterForegroundTask.saveData(
      key: 'profile_ssid',
      value: profile.ssid,
    );
    await FlutterForegroundTask.saveData(
      key: 'profile_gateway',
      value: profile.gatewayIp,
    );
    await FlutterForegroundTask.saveData(
      key: 'profile_driver',
      value: profile.driverType.name,
    );
    await FlutterForegroundTask.saveData(
      key: 'poll_interval_seconds',
      value: pollingIntervalSeconds,
    );

    final formatted = formatOngoingNotification(
      profile: profile,
      status: latestStatus,
      balance: latestBalance,
    );

    final dataLabel = latestBalance?.mainDataMb != null
        ? TelemetryFormatters.formatDataMb(latestBalance!.mainDataMb!)
        : null;

    if (await isRunning()) {
      await FlutterForegroundTask.updateService(
        foregroundTaskOptions: ForegroundTaskOptions(
          eventAction:
              ForegroundTaskEventAction.repeat(pollingIntervalSeconds * 1000),
          autoRunOnBoot: false,
          autoRunOnMyPackageReplaced: false,
        ),
        notificationTitle: formatted.title,
        notificationText: formatted.body,
        notificationButtons: const [
          NotificationButton(id: refreshActionId, text: 'Refresh'),
        ],
      );
      FlutterForegroundTask.sendDataToTask({
        'command': 'configure',
        'profile': profile.toDbMap(),
        'intervalSeconds': pollingIntervalSeconds,
        'dataLeftLabel': dataLabel,
      });
      return;
    }

    await FlutterForegroundTask.startService(
      serviceId: _serviceNotificationId,
      // Android 14/15/16 compliance: strictly connectedDevice, NEVER dataSync.
      serviceTypes: const [ForegroundServiceTypes.connectedDevice],
      notificationTitle: formatted.title,
      notificationText: formatted.body,
      notificationButtons: const [
        NotificationButton(id: refreshActionId, text: 'Refresh'),
      ],
      callback: startMiFiMonitorCallback,
    );
  }

  /// Pushes fresh UI telemetry or balance label directly into the ongoing notification.
  Future<void> syncNotificationSnapshot({
    required MiFiProfile profile,
    required MiFiStatus status,
    DataBalance? balance,
  }) async {
    if (!_isSupportedPlatform) return;
    if (!(await isRunning())) return;

    final formatted = formatOngoingNotification(
      profile: profile,
      status: status,
      balance: balance,
    );

    await FlutterForegroundTask.updateService(
      notificationTitle: formatted.title,
      notificationText: formatted.body,
    );

    if (balance?.mainDataMb != null) {
      FlutterForegroundTask.sendDataToTask({
        'command': 'update_balance_label',
        'dataLeftLabel':
            TelemetryFormatters.formatDataMb(balance!.mainDataMb!),
      });
    }
  }

  /// Stops the foreground service immediately when off-network or disabled (FR-09).
  Future<void> stop() async {
    if (!_isSupportedPlatform) return;
    if (await isRunning()) {
      await FlutterForegroundTask.stopService();
    }
  }
}
