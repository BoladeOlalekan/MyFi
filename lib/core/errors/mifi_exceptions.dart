/// Typed exception hierarchy for MyFi hardware, network, and carrier operations.
///
/// Every exception exposes a concise, user-safe [userMessage] so raw stack traces
/// or generic HTTP codes are never shown in the UI (NFR-06).
library;

sealed class MiFiException implements Exception {
  const MiFiException(this.userMessage, {this.technicalDetail});

  final String userMessage;
  final String? technicalDetail;

  @override
  String toString() =>
      technicalDetail == null ? userMessage : '$userMessage ($technicalDetail)';
}

/// Thrown by [LocalOnlyHttpInterceptor] when a request targets a non-RFC1918 host.
final class NonLocalHostBlockedException extends MiFiException {
  const NonLocalHostBlockedException(String host)
      : super(
          'Blocked outbound request to non-local host for security.',
          technicalDetail: 'Blocked host: $host',
        );
}

/// Thrown when the MiFi gateway cannot be reached over the active Wi-Fi LAN.
final class GatewayUnreachableException extends MiFiException {
  const GatewayUnreachableException({String? gatewayIp, String? detail})
      : super(
          gatewayIp == null
              ? 'MiFi router is unreachable. Check your Wi-Fi connection.'
              : 'Cannot reach MiFi at $gatewayIp. Ensure you are connected to its Wi-Fi.',
          technicalDetail: detail,
        );
}

/// Thrown when admin credentials are missing, invalid, or rejected by the router.
final class MiFiAuthException extends MiFiException {
  const MiFiAuthException({
    String message = 'Router authentication failed. Verify your admin password.',
    String? detail,
    this.requiresCredentials = false,
  }) : super(message, technicalDetail: detail);

  final bool requiresCredentials;
}

/// Thrown when the router returns malformed XML/JSON or an unexpected firmware code.
final class MiFiProtocolException extends MiFiException {
  const MiFiProtocolException(
    super.userMessage, {
    super.technicalDetail,
    this.errorCode,
  });

  final String? errorCode;
}

/// Thrown when the MiFi firmware does not support local USSD execution.
final class UssdUnsupportedException extends MiFiException {
  const UssdUnsupportedException({String? detail})
      : super(
          'This MiFi firmware does not support USSD queries.',
          technicalDetail: detail,
        );
}

/// Thrown when a USSD request does not return a carrier reply within the timeout.
final class UssdTimeoutException extends MiFiException {
  const UssdTimeoutException({String? detail})
      : super(
          'Carrier USSD query timed out. Try again or check SMS balance.',
          technicalDetail: detail,
        );
}

/// Thrown when no supported MiFi hardware driver matches the detected gateway.
final class UnsupportedHardwareException extends MiFiException {
  const UnsupportedHardwareException(String gatewayIp)
      : super(
          'No supported MiFi firmware detected at $gatewayIp.',
          technicalDetail: 'Probed all registered MiFi drivers on $gatewayIp',
        );
}

/// Thrown when onboarding auto-detection exceeds the bounded discovery window.
final class DiscoveryTimeoutException extends MiFiException {
  const DiscoveryTimeoutException({required int timeoutSeconds, String? gatewayIp})
      : super(
          'Router detection timed out after ${timeoutSeconds}s. Check your MiFi Wi-Fi connection or enter the gateway IP manually.',
          technicalDetail: gatewayIp == null
              ? 'Discovery timed out after ${timeoutSeconds}s'
              : 'Discovery timed out on $gatewayIp after ${timeoutSeconds}s',
        );
}
