import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:network_info_plus/network_info_plus.dart';

import '../constants/network_constants.dart';
import '../utils/debug_logger.dart';
import '../utils/formatters.dart';

/// Current snapshot of the Android device's local Wi-Fi link.
class WifiNetworkSnapshot {
  const WifiNetworkSnapshot({
    required this.isConnectedToWifi,
    this.ssid,
    this.gatewayIp,
    this.localIp,
  });

  final bool isConnectedToWifi;
  final String? ssid;
  final String? gatewayIp;
  final String? localIp;

  bool get hasUsableGateway =>
      gatewayIp != null && NetworkConstants.isRfc1918PrivateIp(gatewayIp!);

  @override
  String toString() =>
      'WifiNetworkSnapshot(wifi: $isConnectedToWifi, ssid: $ssid, gateway: $gatewayIp)';
}

/// Resolves the active Wi-Fi SSID and router gateway IP dynamically via
/// `network_info_plus` and `connectivity_plus`. Never hardcodes a single IP.
class GatewayDetector {
  GatewayDetector({
    NetworkInfo? networkInfo,
    Connectivity? connectivity,
  })  : _networkInfo = networkInfo ?? NetworkInfo(),
        _connectivity = connectivity ?? Connectivity();

  final NetworkInfo _networkInfo;
  final Connectivity _connectivity;

  /// Inspects current Wi-Fi connectivity, SSID, and gateway IP.
  Future<WifiNetworkSnapshot> getCurrentNetwork() async {
    try {
      final results = await _connectivity.checkConnectivity();
      final isWifi = results.contains(ConnectivityResult.wifi);
      MyFiLog.d('Wifi', 'connectivity=$results isWifi=$isWifi');
      if (!isWifi) {
        return const WifiNetworkSnapshot(isConnectedToWifi: false);
      }

      final rawSsid = await _safeCall(_networkInfo.getWifiName);
      final rawGateway = await _safeCall(_networkInfo.getWifiGatewayIP);
      final rawLocalIp = await _safeCall(_networkInfo.getWifiIP);

      final cleanedSsid = TelemetryFormatters.cleanSsid(rawSsid);
      final normalizedGateway = rawGateway == null
          ? null
          : NetworkConstants.normalizeGatewayIp(rawGateway);

      // If DHCP gateway wasn't reported by Android but local IP was (e.g. 192.168.8.104),
      // infer the .1 subnet gateway as a dynamic heuristic (never hardcoded to 192.168.8.1).
      final resolvedGateway =
          normalizedGateway ?? _inferSubnetGatewayFromLocalIp(rawLocalIp);

      MyFiLog.d(
        'Wifi',
        'rawSsid=$rawSsid cleanedSsid="$cleanedSsid" rawGateway=$rawGateway localIp=$rawLocalIp resolvedGateway=$resolvedGateway',
      );

      return WifiNetworkSnapshot(
        isConnectedToWifi: true,
        ssid: cleanedSsid.isEmpty ? null : cleanedSsid,
        gatewayIp: resolvedGateway,
        localIp: rawLocalIp,
      );
    } catch (_) {
      return const WifiNetworkSnapshot(isConnectedToWifi: false);
    }
  }

  /// Emits fresh [WifiNetworkSnapshot] events whenever Wi-Fi connectivity changes.
  Stream<WifiNetworkSnapshot> watchWifiChanges() {
    return _connectivity.onConnectivityChanged.asyncMap((_) {
      return getCurrentNetwork();
    });
  }

  static String? _inferSubnetGatewayFromLocalIp(String? localIp) {
    if (localIp == null) return null;
    final normalized = NetworkConstants.normalizeGatewayIp(localIp);
    if (normalized == null) return null;
    final octets = normalized.split('.');
    if (octets.length != 4) return null;
    final candidate = '${octets[0]}.${octets[1]}.${octets[2]}.1';
    return NetworkConstants.isRfc1918PrivateIp(candidate) ? candidate : null;
  }

  Future<String?> _safeCall(Future<String?> Function() fn) async {
    try {
      return await fn();
    } catch (_) {
      return null;
    }
  }
}
