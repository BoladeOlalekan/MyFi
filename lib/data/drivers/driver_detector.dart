import 'package:dio/dio.dart';

import '../../core/constants/network_constants.dart';
import '../../core/errors/mifi_exceptions.dart';
import '../../core/utils/debug_logger.dart';
import '../../domain/entities/mifi_profile.dart';
import '../../domain/entities/mifi_status.dart';
import 'alcatel_driver.dart';
import 'boosteven_driver.dart';
import 'dlink_driver.dart';
import 'huawei_hilink_driver.dart';
import 'mifi_driver.dart';
import 'tplink_driver.dart';
import 'zlt_driver.dart';
import 'zte_driver.dart';

/// Result returned when [DriverDetector] identifies a MiFi router at a gateway IP.
class DriverDetectionResult {
  const DriverDetectionResult({
    required this.driver,
    required this.gatewayIp,
    this.initialStatus,
  });

  final MiFiDriver driver;
  final String gatewayIp;
  final MiFiStatus? initialStatus;
}

/// Extensible hardware driver registry & auto-discovery factory (NFR-05).
///
/// Probes registered drivers in order against a dynamically resolved gateway IP.
class DriverDetector {
  DriverDetector({
    List<MiFiDriver>? hardwareDrivers,
    bool? wakeUpGateway,
  })  : _wakeUpGateway = wakeUpGateway ?? (hardwareDrivers == null),
        _hardwareDrivers = hardwareDrivers ??
            [
              HuaweiHiLinkDriver(),
              ZteDriver(),
              ZltDriver(),
              AlcatelDriver(),
              TpLinkDriver(),
              BoostevenDriver(),
              DLinkDriver(),
            ];

  final List<MiFiDriver> _hardwareDrivers;
  final bool _wakeUpGateway;

  List<MiFiDriver> get registeredHardwareDrivers =>
      List.unmodifiable(_hardwareDrivers);

  /// Returns the registered [MiFiDriver] instance for a saved profile type.
  MiFiDriver getDriver(MiFiDriverType type) {
    return _hardwareDrivers.firstWhere(
      (d) => d.driverType == type,
      orElse: () => _hardwareDrivers.first,
    );
  }

  /// Auto-probes [gatewayIp] against all registered hardware drivers in parallel
  /// (preserving registration priority when selecting a match) and optionally
  /// fetches an initial unauthenticated telemetry snapshot.
  Future<DriverDetectionResult> detect(String gatewayIp) async {
    MyFiLog.d('Detect', '=== Starting driver probe on http://$gatewayIp ===');

    // Wake sleeping MiFi HTTP daemons (e.g., ZLT M80 PLUS mini_httpd which
    // returns HTTP 302 + brief Connection refused while spinning up port 80).
    if (_wakeUpGateway) {
      await _ensureGatewayAwake(gatewayIp);
    }

    final probeResults = await Future.wait<bool>(
      _hardwareDrivers.map((driver) async {
        final sw = Stopwatch()..start();
        try {
          final matched = await driver.probe(gatewayIp);
          MyFiLog.d(
            'Detect',
            '${driver.driverType.displayName} probe($gatewayIp) => $matched (${sw.elapsedMilliseconds}ms)',
          );
          return matched;
        } catch (e) {
          MyFiLog.d(
            'Detect',
            '${driver.driverType.displayName} probe($gatewayIp) threw $e (${sw.elapsedMilliseconds}ms)',
          );
          return false;
        }
      }),
    );

    MiFiDriver? matchedDriver;
    for (var i = 0; i < _hardwareDrivers.length; i++) {
      if (probeResults[i]) {
        matchedDriver = _hardwareDrivers[i];
        break;
      }
    }

    if (matchedDriver == null) {
      MyFiLog.d('Detect', 'No driver matched $gatewayIp');
      throw UnsupportedHardwareException(gatewayIp);
    }

    MyFiLog.d(
      'Detect',
      'Matched driver: ${matchedDriver.driverType.displayName} on $gatewayIp',
    );

    MiFiStatus? initialStatus;
    try {
      initialStatus = await matchedDriver.fetchStatus(gatewayIp);
      MyFiLog.d(
        'Detect',
        'Initial status OK: batt=${initialStatus.battery.percentage}% carrier=${initialStatus.signal.detectedCarrier.name} model=${initialStatus.deviceModel}',
      );
    } catch (e) {
      MyFiLog.d('Detect', 'Initial unauthenticated status skipped/failed: $e');
      // Some firmwares require auth before returning status; probe still succeeded.
    }

    return DriverDetectionResult(
      driver: matchedDriver,
      gatewayIp: gatewayIp,
      initialStatus: initialStatus,
    );
  }

  /// Sends a lightweight non-redirecting root check to wake battery-powered
  /// MiFi web servers that sleep when idle (returning 302 + ~1.5s restart gap).
  Future<void> _ensureGatewayAwake(String gatewayIp) async {
    final client = MiFiHttpClientFactory.create(enableWakeUpRetry: false);
    try {
      for (var attempt = 0; attempt < 3; attempt++) {
        try {
          final res = await client.dio.get<String>(
            'http://$gatewayIp/',
            options: Options(
              followRedirects: false,
              validateStatus: (_) => true,
            ),
          );
          final code = res.statusCode ?? 0;
          MyFiLog.d(
            'WakeUp',
            'GET http://$gatewayIp/ attempt ${attempt + 1} -> HTTP $code',
          );
          // 302/301 from a sleeping wake-up stub means the real daemon is booting.
          if (code >= 300 && code < 400 && attempt < 2) {
            await Future<void>.delayed(NetworkConstants.routerWakeUpDelay);
            continue;
          }
          // Server is awake and responding directly (200/401/403/404).
          return;
        } on DioException catch (e) {
          final isRefused = e.type == DioExceptionType.connectionError ||
              e.type == DioExceptionType.unknown ||
              (e.message?.toLowerCase().contains('connection refused') ?? false);
          MyFiLog.d(
            'WakeUp',
            'GET http://$gatewayIp/ attempt ${attempt + 1} error=${e.type.name}',
          );
          if (isRefused && attempt < 2) {
            await Future<void>.delayed(NetworkConstants.routerWakeUpDelay);
            continue;
          }
          return;
        } catch (_) {
          return;
        }
      }
    } finally {
      client.dio.close();
    }
  }
}
