import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymifi/core/errors/mifi_exceptions.dart';
import 'package:mymifi/data/drivers/mifi_driver.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return handler(options);
  }
}

void main() {
  group('RouterWakeUpInterceptor', () {
    test('retries same-host HTTP 302 wake-up stub and succeeds', () async {
      var calls = 0;
      final adapter = _Adapter((req) {
        calls++;
        if (calls == 1) {
          return ResponseBody.fromString(
            'Redirecting',
            302,
            headers: {
              'location': ['http://192.168.8.1'],
            },
          );
        }
        return ResponseBody.fromString('<response>OK</response>', 200);
      });

      final client = MiFiHttpClientFactory.create(
        adapter: adapter,
        enableWakeUpRetry: true,
        wakeUpRetryDelay: Duration.zero,
      );

      final res = await client.dio.get<String>(
        'http://192.168.8.1/api/webserver/SesTokInfo',
        options: Options(followRedirects: false),
      );
      expect(res.statusCode, 200);
      expect(res.data, '<response>OK</response>');
      expect(calls, 2);
    });

    test('retries transient Connection refused and falls back to HTTPS when port 80 stays closed',
        () async {
      final adapter = _Adapter((req) {
        if (req.uri.scheme == 'http') {
          throw DioException(
            requestOptions: req,
            type: DioExceptionType.connectionError,
            message: 'Connection refused',
          );
        }
        expect(req.uri.scheme, 'https');
        expect(req.headers['Referer'], 'https://192.168.8.1/index.html');
        return ResponseBody.fromString('{"status":"ok"}', 200);
      });

      final client = MiFiHttpClientFactory.create(
        adapter: adapter,
        enableWakeUpRetry: true,
        wakeUpRetryDelay: Duration.zero,
      );

      final res = await client.dio.get<String>(
        'http://192.168.8.1/goform/goform_get_cmd_process',
        options: Options(headers: {'Referer': 'http://192.168.8.1/index.html'}),
      );
      expect(res.statusCode, 200);
      expect(res.data, '{"status":"ok"}');
      expect(adapter.requests.map((r) => r.uri.scheme).toList(), [
        'http',
        'http',
        'https',
      ]);
    });

    test('follows HTTP -> HTTPS 302 redirect on same local IP for POST requests',
        () async {
      final adapter = _Adapter((req) {
        if (req.uri.scheme == 'http') {
          return ResponseBody.fromString(
            '',
            302,
            headers: {
              'location': ['https://192.168.1.1/jrd/webapi'],
            },
          );
        }
        expect(req.method, 'POST');
        expect(req.data, '{"id":"1"}');
        return ResponseBody.fromString('{"result":"ok"}', 200);
      });

      final client = MiFiHttpClientFactory.create(
        adapter: adapter,
        enableWakeUpRetry: true,
        wakeUpRetryDelay: Duration.zero,
      );

      final res = await client.dio.post<String>(
        'http://192.168.1.1/jrd/webapi',
        data: '{"id":"1"}',
        options: Options(followRedirects: false),
      );
      expect(res.statusCode, 200);
      expect(res.data, '{"result":"ok"}');
    });

    test('does not retry 404 Not Found and still blocks non-local hosts',
        () async {
      var calls = 0;
      final adapter = _Adapter((req) {
        calls++;
        return ResponseBody.fromString('Not Found', 404);
      });

      final client = MiFiHttpClientFactory.create(
        adapter: adapter,
        enableWakeUpRetry: true,
        wakeUpRetryDelay: Duration.zero,
      );

      final res = await client.dio.get<String>('http://192.168.8.1/missing');
      expect(res.statusCode, 404);
      expect(calls, 1);

      await expectLater(
        client.dio.get<String>('https://example.com/api'),
        throwsA(
          isA<DioException>().having(
            (e) => e.error,
            'error',
            isA<NonLocalHostBlockedException>(),
          ),
        ),
      );
    });
  });
}
