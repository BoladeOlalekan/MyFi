import 'package:dio/dio.dart';

import '../constants/network_constants.dart';
import '../errors/mifi_exceptions.dart';
import '../utils/debug_logger.dart';

/// Shared local-LAN resilience interceptor for all [MiFiDriver] HTTP clients.
///
/// Automatically handles two real-world MiFi quirks across every vendor driver:
/// 1. **Sleeping HTTP daemons (e.g., ZLT `mini_httpd`):** When a battery-powered
///    router replies `HTTP 302` to its root wake-up stub or transiently refuses
///    TCP connections (`Connection refused`) while booting port 80, waits
///    [retryDelay] and retries the request once.
/// 2. **HTTPS-only or HTTP->HTTPS redirecting portals:** If an RFC1918 router
///    redirects `http://<ip>` to `https://<ip>` (even on POST) or refuses port 80
///    after a wake-up retry, transparently retries on `https://<same-ip>`.
///
/// Safety guarantees:
/// - Never retries non-local hosts ([NonLocalHostBlockedException]).
/// - Never retries HTTP `4xx`/`5xx` responses (keeps non-matching probes fast and
///   prevents duplicate SMS/USSD submissions).
/// - All retries re-enter [Dio.fetch], so [LocalOnlyHttpInterceptor] validates
///   every retried URI.
class RouterWakeUpInterceptor extends Interceptor {
  RouterWakeUpInterceptor({
    required Dio dio,
    Duration? retryDelay,
    int maxWakeRetries = 1,
    bool enableHttpsFallback = true,
    bool allowLoopbackForTests = false,
  })  : _dio = dio,
        _retryDelay = retryDelay ?? NetworkConstants.routerWakeUpDelay,
        _maxWakeRetries = maxWakeRetries,
        _enableHttpsFallback = enableHttpsFallback,
        _allowLoopbackForTests = allowLoopbackForTests;

  final Dio _dio;
  final Duration _retryDelay;
  final int _maxWakeRetries;
  final bool _enableHttpsFallback;
  final bool _allowLoopbackForTests;

  static const skipKey = 'skipWakeUpInterceptor';
  static const _retryCountKey = '_myfiWakeRetryCount';
  static const _httpsTriedKey = '_myfiHttpsFallbackTried';

  @override
  Future<void> onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) async {
    final req = response.requestOptions;
    if (req.extra[skipKey] == true) {
      handler.next(response);
      return;
    }

    final status = response.statusCode ?? 0;
    if (status >= 300 && status < 400) {
      final location = response.headers.value('location')?.trim();
      final retryCount = (req.extra[_retryCountKey] as int?) ?? 0;

      // Case A: HTTP -> HTTPS redirect on the exact same allowed local gateway IP
      if (_enableHttpsFallback &&
          req.uri.scheme == 'http' &&
          location != null &&
          location.toLowerCase().startsWith('https://')) {
        final target = Uri.tryParse(location);
        if (target != null &&
            target.host == req.uri.host &&
            NetworkConstants.isAllowedLocalHost(
              target.host,
              allowLoopback: _allowLoopbackForTests,
            ) &&
            req.extra[_httpsTriedKey] != true) {
          MyFiLog.d(
            'HttpRetry',
            'Following HTTP->$status HTTPS redirect on ${req.uri.host}${req.uri.path}',
          );
          try {
            final httpsReq = _cloneWithUri(
              req,
              req.uri.replace(scheme: 'https'),
              extra: {
                ...req.extra,
                _httpsTriedKey: true,
              },
            );
            final retried = await _dio.fetch<dynamic>(httpsReq);
            handler.resolve(retried);
            return;
          } on DioException catch (e) {
            handler.reject(e);
            return;
          }
        }
      }

      // Case B: Sleeping wake-up stub redirecting back to http://<same-ip>
      if (retryCount < _maxWakeRetries &&
          _isSameHostWakeRedirect(req.uri, location)) {
        MyFiLog.d(
          'HttpRetry',
          'Router wake-up HTTP $status on ${req.uri.host}${req.uri.path}; waiting ${_retryDelay.inMilliseconds}ms',
        );
        if (_retryDelay > Duration.zero) {
          await Future<void>.delayed(_retryDelay);
        }
        try {
          final retriedReq = _cloneWithUri(
            req,
            req.uri,
            extra: {
              ...req.extra,
              _retryCountKey: retryCount + 1,
            },
          );
          final retried = await _dio.fetch<dynamic>(retriedReq);
          handler.resolve(retried);
          return;
        } on DioException catch (e) {
          handler.reject(e);
          return;
        }
      }
    }

    handler.next(response);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final req = err.requestOptions;
    if (req.extra[skipKey] == true ||
        err.error is NonLocalHostBlockedException) {
      handler.next(err);
      return;
    }

    if (!_isWakeableConnectionRefusal(err)) {
      handler.next(err);
      return;
    }

    final retryCount = (req.extra[_retryCountKey] as int?) ?? 0;
    if (retryCount < _maxWakeRetries) {
      MyFiLog.d(
        'HttpRetry',
        'Transient connection refusal on ${req.uri.host}${req.uri.path}; waiting ${_retryDelay.inMilliseconds}ms before retry ${retryCount + 1}',
      );
      if (_retryDelay > Duration.zero) {
        await Future<void>.delayed(_retryDelay);
      }
      try {
        final retriedReq = _cloneWithUri(
          req,
          req.uri,
          extra: {
            ...req.extra,
            _retryCountKey: retryCount + 1,
          },
        );
        final res = await _dio.fetch<dynamic>(retriedReq);
        handler.resolve(res);
        return;
      } on DioException catch (retryErr) {
        // Fall through to optional HTTPS fallback if still refused on http://
        err = retryErr;
      }
    }

    // Optional HTTPS fallback when port 80 stays closed on an HTTPS-only local router
    if (_enableHttpsFallback &&
        req.uri.scheme == 'http' &&
        req.extra[_httpsTriedKey] != true &&
        _isWakeableConnectionRefusal(err) &&
        NetworkConstants.isAllowedLocalHost(
          req.uri.host,
          allowLoopback: _allowLoopbackForTests,
        )) {
      MyFiLog.d(
        'HttpRetry',
        'Port 80 refused on ${req.uri.host}; attempting HTTPS fallback for ${req.uri.path}',
      );
      try {
        final httpsReq = _cloneWithUri(
          req,
          req.uri.replace(scheme: 'https'),
          extra: {
            ...req.extra,
            _httpsTriedKey: true,
            _retryCountKey: _maxWakeRetries,
          },
        );
        final res = await _dio.fetch<dynamic>(httpsReq);
        handler.resolve(res);
        return;
      } on DioException catch (_) {
        // Preserve original error if HTTPS also fails
      }
    }

    handler.next(err);
  }

  static bool _isWakeableConnectionRefusal(DioException err) {
    if (err.type == DioExceptionType.connectionError) return true;
    if (err.type == DioExceptionType.unknown) {
      final msg = '${err.message ?? ''} ${err.error ?? ''}'.toLowerCase();
      return msg.contains('connection refused') ||
          msg.contains('connection reset');
    }
    return false;
  }

  static bool _isSameHostWakeRedirect(Uri original, String? location) {
    if (location == null || location.isEmpty) return false;
    final target = Uri.tryParse(location);
    if (target == null) return false;
    return target.host == original.host &&
        (target.path.isEmpty || target.path == '/');
  }

  static RequestOptions _cloneWithUri(
    RequestOptions source,
    Uri newUri, {
    required Map<String, dynamic> extra,
  }) {
    final updatedHeaders = Map<String, dynamic>.from(source.headers);
    if (newUri.scheme != source.uri.scheme) {
      for (final key in ['Referer', 'Origin']) {
        final val = updatedHeaders[key]?.toString();
        if (val != null && val.startsWith('${source.uri.scheme}://')) {
          updatedHeaders[key] =
              val.replaceFirst('${source.uri.scheme}://', '${newUri.scheme}://');
        }
      }
    }
    return source.copyWith(
      path: newUri.toString(),
      headers: updatedHeaders,
      extra: extra,
    );
  }
}
