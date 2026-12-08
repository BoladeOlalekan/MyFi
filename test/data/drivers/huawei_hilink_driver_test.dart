import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymifi/core/constants/carrier_constants.dart';
import 'package:mymifi/core/errors/mifi_exceptions.dart';
import 'package:mymifi/data/drivers/huawei_hilink_driver.dart';
import 'package:mymifi/domain/entities/battery_info.dart';
import 'package:mymifi/domain/entities/mifi_credentials.dart';
import 'package:mymifi/domain/entities/signal_info.dart';

typedef _MockHandler = ResponseBody Function(RequestOptions options);

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.handler);

  final _MockHandler handler;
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

ResponseBody _xmlResponse(
  String body, {
  int status = 200,
  Map<String, List<String>>? headers,
}) {
  return ResponseBody.fromString(
    body,
    status,
    headers: {
      Headers.contentTypeHeader: ['text/xml; charset=utf-8'],
      ...?headers,
    },
  );
}

void main() {
  const gateway = '192.168.8.1';
  const creds = MiFiCredentials(username: 'admin', password: 'secret-password');

  group('HuaweiHiLinkDriver.encodeHuaweiPassword', () {
    test('encodes password_type=4 using SHA-256 + Base64', () {
      final expectedPassSha = sha256.convert(utf8.encode('pass123')).toString();
      final expectedPassB64 = base64Encode(utf8.encode(expectedPassSha));
      final expectedFinalSha = sha256
          .convert(utf8.encode('admin${expectedPassB64}tok_xyz'))
          .toString();
      final expected = base64Encode(utf8.encode(expectedFinalSha));

      final actual = HuaweiHiLinkDriver.encodeHuaweiPassword(
        username: 'admin',
        password: 'pass123',
        token: 'tok_xyz',
        passwordType: 4,
      );
      expect(actual, expected);
    });

    test('encodes legacy password_type=0 as plain Base64', () {
      final actual = HuaweiHiLinkDriver.encodeHuaweiPassword(
        username: 'admin',
        password: 'pass123',
        token: 'ignored',
        passwordType: 0,
      );
      expect(actual, base64Encode(utf8.encode('pass123')));
    });
  });

  group('HuaweiHiLinkDriver endpoints', () {
    test('probe succeeds when SesTokInfo XML contains SesInfo/TokInfo',
        () async {
      final adapter = _RecordingAdapter((req) {
        if (req.uri.path == '/api/webserver/SesTokInfo') {
          return _xmlResponse(
            '<response><SesInfo>SessionID=abc</SesInfo><TokInfo>tok1</TokInfo></response>',
          );
        }
        return _xmlResponse('<error><code>404</code></error>', status: 404);
      });

      final driver = HuaweiHiLinkDriver(httpClientAdapter: adapter);
      expect(await driver.probe(gateway), isTrue);
    });

    test('fetchStatus parses unauthenticated telemetry, traffic, and PLMN',
        () async {
      final adapter = _RecordingAdapter((req) {
        switch (req.uri.path) {
          case '/api/webserver/SesTokInfo':
            return _xmlResponse(
              '<response><SesInfo>SessionID=s1</SesInfo><TokInfo>t1</TokInfo></response>',
            );
          case '/api/monitoring/status':
            return _xmlResponse('''
              <response>
                <BatteryPercent>74</BatteryPercent>
                <BatteryStatus>1</BatteryStatus>
                <SignalIcon>4</SignalIcon>
                <CurrentNetworkType>101</CurrentNetworkType>
                <CurrentWifiUser>3</CurrentWifiUser>
              </response>
            ''');
          case '/api/monitoring/traffic-statistics':
            return _xmlResponse('''
              <response>
                <CurrentDownload>524288000</CurrentDownload>
                <CurrentUpload>104857600</CurrentUpload>
                <TotalDownload>10737418240</TotalDownload>
                <TotalUpload>1073741824</TotalUpload>
                <CurrentConnectTime>3600</CurrentConnectTime>
              </response>
            ''');
          case '/api/net/current-plmn':
            return _xmlResponse('''
              <response>
                <FullName>MTN-NG</FullName>
                <Numeric>62130</Numeric>
              </response>
            ''');
          case '/api/device/basic_information':
            return _xmlResponse('<response><devicename>E5577Cs-321</devicename></response>');
          default:
            return _xmlResponse('', status: 404);
        }
      });

      final driver = HuaweiHiLinkDriver(httpClientAdapter: adapter);
      final status = await driver.fetchStatus(gateway);

      expect(status.battery.percentage, 74);
      expect(status.battery.chargingState, BatteryChargingState.charging);
      expect(status.signal.bars, 4);
      expect(status.signal.networkGeneration, NetworkGeneration.fourGPlus);
      expect(status.signal.detectedCarrier, CarrierType.mtn);
      expect(status.connectedClientsCount, 3);
      expect(status.sessionDownloadBytes, 524288000);
      expect(status.deviceModel, 'E5577Cs-321');
      // Never called login for unauthenticated status poll
      expect(
        adapter.requests.any((r) => r.uri.path == '/api/user/login'),
        isFalse,
      );
    });

    test('ephemeral session logs in, rotates CSRF token, reads SMS, and always logs out',
        () async {
      final adapter = _RecordingAdapter((req) {
        switch (req.uri.path) {
          case '/api/webserver/SesTokInfo':
            return _xmlResponse(
              '<response><SesInfo>SessionID=init</SesInfo><TokInfo>tok_init</TokInfo></response>',
            );
          case '/api/user/state-login':
            return _xmlResponse('<response><password_type>4</password_type></response>');
          case '/api/user/login':
            return _xmlResponse(
              '<response>OK</response>',
              headers: {
                'set-cookie': ['SessionID=authed_cookie; Path=/'],
                '__requestverificationtoken': ['tok_after_login#extra'],
              },
            );
          case '/api/sms/sms-list':
            expect(
              req.headers['__RequestVerificationToken'],
              'tok_after_login',
            );
            return _xmlResponse(
              '''
              <response>
                <Messages>
                  <Message>
                    <Index>40001</Index>
                    <Phone>MTN</Phone>
                    <Content>Your data balance is 12.4GB valid till 20/01/2027.</Content>
                    <Date>2026-12-07 10:15:00</Date>
                    <Smstat>0</Smstat>
                  </Message>
                </Messages>
              </response>
              ''',
              headers: {
                '__requestverificationtoken': ['tok_for_logout'],
              },
            );
          case '/api/user/logout':
            expect(req.headers['__RequestVerificationToken'], 'tok_for_logout');
            return _xmlResponse('<response>OK</response>');
          default:
            return _xmlResponse('', status: 404);
        }
      });

      final driver = HuaweiHiLinkDriver(httpClientAdapter: adapter);
      final messages = await driver.fetchRecentSms(gateway, creds);

      expect(messages, hasLength(1));
      expect(messages.first.sender, 'MTN');
      expect(messages.first.body, contains('12.4GB'));
      expect(messages.first.isRead, isFalse);

      // Verify exact Ephemeral Session order: login -> sms-list -> logout
      final paths = adapter.requests.map((r) => r.uri.path).toList();
      expect(paths.indexOf('/api/user/login'), lessThan(paths.indexOf('/api/sms/sms-list')));
      expect(paths.indexOf('/api/sms/sms-list'), lessThan(paths.indexOf('/api/user/logout')));
    });

    test('sendUssd polls /api/ussd/get until reply returns and logs out',
        () async {
      var pollCount = 0;
      final adapter = _RecordingAdapter((req) {
        switch (req.uri.path) {
          case '/api/webserver/SesTokInfo':
            return _xmlResponse(
              '<response><SesInfo>SessionID=s</SesInfo><TokInfo>t0</TokInfo></response>',
            );
          case '/api/user/state-login':
            return _xmlResponse('<response><password_type>4</password_type></response>');
          case '/api/user/login':
            return _xmlResponse(
              '<response>OK</response>',
              headers: {'__requestverificationtoken': ['t1']},
            );
          case '/api/ussd/send':
            return _xmlResponse(
              '<response>OK</response>',
              headers: {'__requestverificationtoken': ['t2']},
            );
          case '/api/ussd/get':
            pollCount++;
            if (pollCount == 1) {
              return _xmlResponse('<error><code>111019</code></error>');
            }
            return _xmlResponse(
              '<response><content>Data Balance: 8.5GB expires 15/01/2027</content></response>',
            );
          case '/api/user/logout':
            return _xmlResponse('<response>OK</response>');
          default:
            return _xmlResponse('', status: 404);
        }
      });

      final driver = HuaweiHiLinkDriver(
        httpClientAdapter: adapter,
        ussdPollInterval: const Duration(milliseconds: 5),
        ussdPollTimeout: const Duration(seconds: 2),
      );
      final reply = await driver.sendUssd(gateway, creds, '*323*4#');

      expect(reply, contains('8.5GB'));
      expect(pollCount, 2);
      expect(adapter.requests.last.uri.path, '/api/user/logout');
    });

    test('throws MiFiAuthException on invalid password (108006)', () async {
      final adapter = _RecordingAdapter((req) {
        if (req.uri.path == '/api/webserver/SesTokInfo') {
          return _xmlResponse(
            '<response><SesInfo>SessionID=s</SesInfo><TokInfo>t0</TokInfo></response>',
          );
        }
        if (req.uri.path == '/api/user/state-login') {
          return _xmlResponse('<response><password_type>4</password_type></response>');
        }
        if (req.uri.path == '/api/user/login') {
          return _xmlResponse('<error><code>108006</code></error>');
        }
        return _xmlResponse('<response>OK</response>');
      });

      final driver = HuaweiHiLinkDriver(httpClientAdapter: adapter);
      await expectLater(
        () => driver.fetchConnectedClients(gateway, creds),
        throwsA(isA<MiFiAuthException>()),
      );
    });
  });
}
