import '../../core/errors/mifi_exceptions.dart';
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
  }) : _hardwareDrivers = hardwareDrivers ??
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
    final probeResults = await Future.wait<bool>(
      _hardwareDrivers.map((driver) async {
        try {
          return await driver.probe(gatewayIp);
        } catch (_) {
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
      throw UnsupportedHardwareException(gatewayIp);
    }

    MiFiStatus? initialStatus;
    try {
      initialStatus = await matchedDriver.fetchStatus(gatewayIp);
    } catch (_) {
      // Some firmwares require auth before returning status; probe still succeeded.
    }

    return DriverDetectionResult(
      driver: matchedDriver,
      gatewayIp: gatewayIp,
      initialStatus: initialStatus,
    );
  }
}
