/// Core networking constants and strict RFC1918 private LAN validation utilities.
///
/// MyFi strictly communicates only over local private networks. No cloud
/// endpoints or external hosts are ever contacted by router HTTP clients.
library;

class NetworkConstants {
  const NetworkConstants._();

  /// Short local LAN HTTP timeouts (NFR-02).
  static const Duration connectTimeout = Duration(seconds: 4);
  static const Duration receiveTimeout = Duration(seconds: 6);
  static const Duration sendTimeout = Duration(seconds: 4);

  /// Hard upper bound for router auto-detection during onboarding.
  /// Allows ~3-4s for battery-powered routers (e.g., ZLT M80 PLUS mini_httpd)
  /// to wake their sleeping web daemon before driver probing completes.
  static const Duration autoDetectTimeout = Duration(seconds: 12);

  /// Delay between retries when a sleeping router's web daemon responds with
  /// a wake-up redirect (HTTP 302) or transient Connection refused while booting.
  static const Duration routerWakeUpDelay = Duration(milliseconds: 1600);

  /// USSD & SMS polling timeouts.
  static const Duration ussdPollTimeout = Duration(seconds: 12);
  static const Duration ussdPollInterval = Duration(milliseconds: 1200);
  static const Duration smsFallbackWaitTimeout = Duration(seconds: 10);
  static const Duration smsFallbackPollInterval = Duration(seconds: 2);

  /// Configurable background polling intervals in seconds (NFR-02).
  static const List<int> pollingIntervalOptionsSeconds = [30, 60, 120, 300];
  static const int defaultPollingIntervalSeconds = 120;

  /// Fast live telemetry refresh interval while the app is open in foreground.
  /// Automatically paused when the app moves to background.
  static const Duration foregroundLivePollInterval = Duration(seconds: 5);

  /// Exponential backoff cap when gateway is unreachable while still on Wi-Fi.
  static const Duration maxBackoffDuration = Duration(minutes: 10);

  /// Common MiFi gateway candidates used ONLY as secondary fallback hints
  /// when the OS fails to report the DHCP gateway IP. Never relied on exclusively.
  static const List<String> fallbackGatewayCandidates = [
    '192.168.8.1',
    '192.168.0.1',
    '192.168.1.1',
    '192.168.100.1',
    '10.0.0.1',
  ];

  /// Returns true if [host] is a valid IPv4 address within RFC1918 private ranges:
  /// - 10.0.0.0/8       (10.0.0.0 – 10.255.255.255)
  /// - 172.16.0.0/12    (172.16.0.0 – 172.31.255.255)
  /// - 192.168.0.0/16   (192.168.0.0 – 192.168.255.255)
  static bool isRfc1918PrivateIp(String host) {
    final trimmed = host.trim();
    final octets = _parseIpv4Octets(trimmed);
    if (octets == null) return false;

    final a = octets[0];
    final b = octets[1];

    // 10.0.0.0/8
    if (a == 10) return true;
    // 172.16.0.0/12
    if (a == 172 && b >= 16 && b <= 31) return true;
    // 192.168.0.0/16
    if (a == 192 && b == 168) return true;

    return false;
  }

  /// Validates that [host] is a valid RFC1918 IPv4 address (or loopback if
  /// [allowLoopback] is explicitly enabled for local test harnesses).
  static bool isAllowedLocalHost(String host, {bool allowLoopback = false}) {
    final trimmed = host.trim().toLowerCase();
    if (allowLoopback && (trimmed == '127.0.0.1' || trimmed == 'localhost')) {
      return true;
    }
    return isRfc1918PrivateIp(trimmed);
  }

  /// Strips optional scheme/path/port and normalizes an IPv4 string, or returns null.
  static String? normalizeGatewayIp(String input) {
    var value = input.trim();
    if (value.isEmpty) return null;
    if (value.startsWith('http://')) {
      value = value.substring(7);
    } else if (value.startsWith('https://')) {
      value = value.substring(8);
    }
    final slashIdx = value.indexOf('/');
    if (slashIdx != -1) {
      value = value.substring(0, slashIdx);
    }
    final colonIdx = value.indexOf(':');
    if (colonIdx != -1) {
      value = value.substring(0, colonIdx);
    }
    return isRfc1918PrivateIp(value) ? value : null;
  }

  static List<int>? _parseIpv4Octets(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return null;
    final octets = <int>[];
    for (final part in parts) {
      if (part.isEmpty || part.length > 3) return null;
      // Reject leading zeros like "010" to prevent octal ambiguity.
      if (part.length > 1 && part.startsWith('0')) return null;
      final n = int.tryParse(part);
      if (n == null || n < 0 || n > 255) return null;
      octets.add(n);
    }
    return octets;
  }
}
