import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymifi/core/constants/carrier_constants.dart';
import 'package:mymifi/core/utils/formatters.dart';
import 'package:mymifi/data/drivers/driver_detector.dart';
import 'package:mymifi/data/drivers/huawei_hilink_driver.dart';
import 'package:mymifi/data/drivers/zlt_driver.dart';
import 'package:mymifi/data/drivers/zte_driver.dart';
import 'package:mymifi/domain/entities/battery_info.dart';
import 'package:mymifi/domain/entities/mifi_credentials.dart';
import 'package:mymifi/domain/entities/mifi_profile.dart';
import 'package:mymifi/domain/entities/signal_info.dart';

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this.handler);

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

ResponseBody _json(Map<String, dynamic> body, {int status = 200}) {
  return ResponseBody.fromString(
    jsonEncode(body),
    status,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

void main() {
  const gateway = '192.168.0.1';
  const creds = MiFiCredentials(username: 'admin', password: 'mtn-password');

  group('ZltDriver', () {
    test('encodes nonce challenge password as base64(sha256(nonce + password))',
        () {
      final digest = sha256.convert(utf8.encode('nonce123pass')).toString();
      final expected = base64Encode(utf8.encode(digest));
      expect(
        ZltDriver.encodeZltNoncePassword(password: 'pass', nonce: 'nonce123'),
        expected,
      );
    });

    test('probe detects /reqproc/proc_get and DriverDetector selects Tozed ZLT',
        () async {
      final adapter = _RecordingAdapter((req) {
        if (req.uri.path == '/reqproc/proc_get') {
          return _json({
            'battery_vol_percent': '81',
            'battery_charging': '0',
            'signalbar': '4',
            'network_type': 'LTE',
            'network_provider': 'MTN-NG',
            'sta_count': '2',
            'device_model': 'ZLT M80 PLUS',
          });
        }
        return ResponseBody.fromString('Not Found', 404);
      });

      final detector = DriverDetector(
        hardwareDrivers: [
          HuaweiHiLinkDriver(httpClientAdapter: adapter),
          ZteDriver(httpClientAdapter: adapter),
          ZltDriver(httpClientAdapter: adapter),
        ],
      );

      final result = await detector.detect(gateway);
      expect(result.driver.driverType, MiFiDriverType.tozedZlt);
      expect(result.initialStatus?.battery.percentage, 81);
      expect(
        result.initialStatus?.battery.chargingState,
        BatteryChargingState.discharging,
      );
      expect(result.initialStatus?.signal.detectedCarrier, CarrierType.mtn);
      expect(
        result.initialStatus?.signal.networkGeneration,
        NetworkGeneration.fourG,
      );
      expect(result.initialStatus?.deviceModel, 'ZLT M80 PLUS');
    });

    test('probe falls back to #index_status root SPA signature when proc_get is gated',
        () async {
      final adapter = _RecordingAdapter((req) {
        if (req.uri.path == '/') {
          return ResponseBody.fromString(
            '<html><script>location.hash="#index_status";</script></html>',
            200,
          );
        }
        return ResponseBody.fromString('', 404);
      });

      final driver = ZltDriver(httpClientAdapter: adapter);
      expect(await driver.probe(gateway), isTrue);
    });

    test('logs in with username + password, reads UCS-2 SMS, and always logs out',
        () async {
      final smsHex = TelemetryFormatters.encodeUcs2Hex(
        'Your Data Balance: 15.50GB Monthly Plan valid till 20/01/2027.',
      );

      final adapter = _RecordingAdapter((req) {
        final cmd = req.queryParameters['cmd']?.toString() ?? '';
        if (req.uri.path == '/reqproc/proc_get' && cmd.contains('random_login')) {
          return _json({'random_login': 'rand99', 'LD': '', 'RD': ''});
        }
        if (req.uri.path == '/reqproc/proc_get' && cmd == 'sms_data_total') {
          return _json({
            'messages': [
              {
                'id': '12',
                'number': 'MTN',
                'content': smsHex,
                'date': '26,12,08,02,15,00,+1',
                'tag': '1',
              },
            ],
          });
        }
        if (req.uri.path == '/reqproc/proc_post') {
          final form = req.data as Map;
          if (form['goformId'] == 'LOGIN') {
            expect(form['username'], 'admin');
            return _json({'result': '0'});
          }
          if (form['goformId'] == 'LOGOUT') {
            return _json({'result': '0'});
          }
        }
        return _json({});
      });

      final driver = ZltDriver(httpClientAdapter: adapter);
      final messages = await driver.fetchRecentSms(gateway, creds);

      expect(messages, hasLength(1));
      expect(messages.first.sender, 'MTN');
      expect(messages.first.body, contains('15.50GB'));

      final postIds = adapter.requests
          .where((r) => r.uri.path == '/reqproc/proc_post')
          .map((r) => (r.data as Map)['goformId'])
          .toList();
      expect(postIds, ['LOGIN', 'LOGOUT']);
    });

    test('sendUssd posts to /reqproc/proc_post and polls ussd_data_info',
        () async {
      final replyHex = TelemetryFormatters.encodeUcs2Hex(
        'Data Balance: 10.25GB expires 19/01/2027.',
      );
      var polls = 0;

      final adapter = _RecordingAdapter((req) {
        final cmd = req.queryParameters['cmd']?.toString() ?? '';
        if (req.uri.path == '/reqproc/proc_get' && cmd.contains('random_login')) {
          return _json({'random_login': '', 'LD': '', 'RD': ''});
        }
        if (req.uri.path == '/reqproc/proc_get' && cmd == 'ussd_data_info') {
          polls++;
          if (polls == 1) {
            return _json({'ussd_data': '', 'ussd_action': '0'});
          }
          return _json({'ussd_data': replyHex, 'ussd_action': '1'});
        }
        if (req.uri.path == '/reqproc/proc_post') {
          return _json({'result': '0'});
        }
        return _json({});
      });

      final driver = ZltDriver(
        httpClientAdapter: adapter,
        ussdPollInterval: const Duration(milliseconds: 5),
        ussdPollTimeout: const Duration(seconds: 2),
      );
      final reply = await driver.sendUssd(gateway, creds, '*323*4#');
      expect(reply, contains('10.25GB'));
      expect(polls, 2);
    });
  });
}
