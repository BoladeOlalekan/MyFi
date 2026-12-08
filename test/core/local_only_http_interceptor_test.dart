import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymifi/core/constants/network_constants.dart';
import 'package:mymifi/core/errors/mifi_exceptions.dart';
import 'package:mymifi/core/network/local_only_http_interceptor.dart';

class _OkAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString('ok', 200);
  }
}

void main() {
  group('NetworkConstants.isRfc1918PrivateIp', () {
    test('accepts valid RFC1918 private LAN addresses', () {
      expect(NetworkConstants.isRfc1918PrivateIp('192.168.8.1'), isTrue);
      expect(NetworkConstants.isRfc1918PrivateIp('192.168.0.1'), isTrue);
      expect(NetworkConstants.isRfc1918PrivateIp('192.168.255.254'), isTrue);
      expect(NetworkConstants.isRfc1918PrivateIp('10.0.0.1'), isTrue);
      expect(NetworkConstants.isRfc1918PrivateIp('10.255.255.1'), isTrue);
      expect(NetworkConstants.isRfc1918PrivateIp('172.16.0.1'), isTrue);
      expect(NetworkConstants.isRfc1918PrivateIp('172.31.255.254'), isTrue);
    });

    test('rejects public IPs, domains, link-local, and malformed inputs', () {
      expect(NetworkConstants.isRfc1918PrivateIp('8.8.8.8'), isFalse);
      expect(NetworkConstants.isRfc1918PrivateIp('1.1.1.1'), isFalse);
      expect(NetworkConstants.isRfc1918PrivateIp('172.15.0.1'), isFalse);
      expect(NetworkConstants.isRfc1918PrivateIp('172.32.0.1'), isFalse);
      expect(NetworkConstants.isRfc1918PrivateIp('192.169.8.1'), isFalse);
      expect(NetworkConstants.isRfc1918PrivateIp('169.254.1.1'), isFalse);
      expect(NetworkConstants.isRfc1918PrivateIp('127.0.0.1'), isFalse);
      expect(NetworkConstants.isRfc1918PrivateIp('google.com'), isFalse);
      expect(NetworkConstants.isRfc1918PrivateIp('192.168.8.256'), isFalse);
      expect(NetworkConstants.isRfc1918PrivateIp('010.0.0.1'), isFalse);
      expect(NetworkConstants.isRfc1918PrivateIp(''), isFalse);
    });
  });

  group('LocalOnlyHttpInterceptor', () {
    late Dio dio;

    setUp(() {
      dio = Dio()
        ..httpClientAdapter = _OkAdapter()
        ..interceptors.add(const LocalOnlyHttpInterceptor());
    });

    test('permits RFC1918 router requests', () async {
      final res = await dio.get<String>('http://192.168.0.1/goform/test');
      expect(res.statusCode, 200);
      expect(res.data, 'ok');
    });

    test('blocks public domain HTTP requests with NonLocalHostBlockedException',
        () async {
      await expectLater(
        () => dio.get<String>('https://example.com/api'),
        throwsA(
          isA<DioException>().having(
            (e) => e.error,
            'error',
            isA<NonLocalHostBlockedException>(),
          ),
        ),
      );
    });

    test('blocks public IP HTTP requests', () async {
      await expectLater(
        () => dio.get<String>('http://8.8.8.8/status'),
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
