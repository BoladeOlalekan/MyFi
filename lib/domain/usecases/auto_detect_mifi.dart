import 'dart:async';

import 'package:uuid/uuid.dart';

import '../../core/constants/carrier_constants.dart';
import '../../core/constants/network_constants.dart';
import '../../core/errors/mifi_exceptions.dart';
import '../../core/network/gateway_detector.dart';
import '../../core/utils/debug_logger.dart';
import '../../data/drivers/driver_detector.dart';
import '../entities/mifi_profile.dart';
import '../entities/mifi_status.dart';

class AutoDetectResult {
  const AutoDetectResult({
    required this.profile,
    required this.networkSnapshot,
    this.initialStatus,
  });

  final MiFiProfile profile;
  final WifiNetworkSnapshot networkSnapshot;
  final MiFiStatus? initialStatus;
}

/// Discovers the active Wi-Fi SSID & gateway IP, probes supported MiFi drivers
/// in parallel within a strict time frame, identifies the SIM carrier, and
/// builds a ready-to-save [MiFiProfile] (FR-01).
class AutoDetectMiFi {
  AutoDetectMiFi({
    required GatewayDetector gatewayDetector,
    required DriverDetector driverDetector,
    Duration? timeout,
  })  : _gatewayDetector = gatewayDetector,
        _driverDetector = driverDetector,
        _timeout = timeout ?? NetworkConstants.autoDetectTimeout;

  final GatewayDetector _gatewayDetector;
  final DriverDetector _driverDetector;
  final Duration _timeout;
  final Uuid _uuid = const Uuid();

  /// Runs bounded auto-discovery using the OS-reported gateway IP or [manualGatewayIp].
  Future<AutoDetectResult> discover({String? manualGatewayIp}) async {
    final snapshot = await _gatewayDetector.getCurrentNetwork();

    final candidates = <String>[];
    if (manualGatewayIp != null && manualGatewayIp.trim().isNotEmpty) {
      final normalized = NetworkConstants.normalizeGatewayIp(manualGatewayIp);
      if (normalized == null) {
        throw NonLocalHostBlockedException(manualGatewayIp);
      }
      candidates.add(normalized);
    } else if (snapshot.hasUsableGateway) {
      // Only probe the active subnet's gateway IP when Android reported it
      candidates.add(snapshot.gatewayIp!);
    } else {
      // Fallback hints only when the OS failed to report the gateway IP
      candidates.addAll(NetworkConstants.fallbackGatewayCandidates);
    }

    final primaryTarget = candidates.isNotEmpty ? candidates.first : null;
    MyFiLog.d(
      'Discover',
      'manualIp=$manualGatewayIp candidates=$candidates timeout=${_timeout.inSeconds}s',
    );

    try {
      return await _probeCandidates(candidates, snapshot).timeout(_timeout);
    } on TimeoutException {
      MyFiLog.d('Discover', 'TIMED OUT after ${_timeout.inSeconds}s on $candidates');
      throw DiscoveryTimeoutException(
        timeoutSeconds: _timeout.inSeconds,
        gatewayIp: primaryTarget,
      );
    }
  }

  Future<AutoDetectResult> _probeCandidates(
    List<String> candidates,
    WifiNetworkSnapshot snapshot,
  ) async {
    final results = await Future.wait<DriverDetectionResult?>(
      candidates.map((ip) async {
        try {
          return await _driverDetector.detect(ip);
        } on UnsupportedHardwareException {
          return null;
        } catch (_) {
          return null;
        }
      }),
    );

    final detected = results.whereType<DriverDetectionResult>().firstOrNull;
    if (detected == null) {
      throw UnsupportedHardwareException(
        candidates.isNotEmpty ? candidates.first : 'unknown',
      );
    }

    final status = detected.initialStatus;
    final carrier = status?.signal.detectedCarrier ?? CarrierType.unknown;
    final ssid = snapshot.ssid ?? '${carrier.displayName} MiFi';
    final profileName = carrier != CarrierType.unknown
        ? '${carrier.displayName} ${detected.driver.driverType.displayName.split(' ').first}'
        : ssid;

    final profile = MiFiProfile(
      id: _uuid.v4(),
      name: profileName,
      ssid: ssid,
      gatewayIp: detected.gatewayIp,
      driverType: detected.driver.driverType,
      carrier: carrier,
      deviceModel: status?.deviceModel,
      createdAt: DateTime.now(),
      lastConnectedAt: DateTime.now(),
    );

    return AutoDetectResult(
      profile: profile,
      networkSnapshot: snapshot,
      initialStatus: status,
    );
  }
}
