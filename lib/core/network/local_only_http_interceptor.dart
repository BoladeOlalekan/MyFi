import 'package:dio/dio.dart';

import '../constants/network_constants.dart';
import '../errors/mifi_exceptions.dart';

/// Security interceptor enforcing NFR-01: zero outbound non-RFC1918 HTTP traffic.
///
/// Every request passing through router [Dio] clients is validated before dispatch.
/// If the target host is not a valid RFC1918 private LAN IPv4 address
/// (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`), the request is rejected
/// immediately with [NonLocalHostBlockedException].
class LocalOnlyHttpInterceptor extends Interceptor {
  const LocalOnlyHttpInterceptor({this.allowLoopbackForTests = false});

  final bool allowLoopbackForTests;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final uri = options.uri;
    final host = uri.host;

    if (!NetworkConstants.isAllowedLocalHost(
      host,
      allowLoopback: allowLoopbackForTests,
    )) {
      handler.reject(
        DioException(
          requestOptions: options,
          type: DioExceptionType.cancel,
          error: NonLocalHostBlockedException(host),
          message: 'Blocked non-RFC1918 host: $host',
        ),
      );
      return;
    }

    handler.next(options);
  }
}
