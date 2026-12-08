import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymifi/core/constants/carrier_constants.dart';
import 'package:mymifi/core/utils/formatters.dart';
import 'package:mymifi/data/drivers/zte_driver.dart';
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

ResponseBody _jsonResponse(Map<String, dynamic> body, {int status = 200}) {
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
  const creds = MiFiCredentials(username: 'admin', password: 'zte-password');

  group('ZteDriver crypto & date helpers', () {
    test('encodes password with SHA-256 + LD salt when LD is present', () {
      final inner =
          sha256.convert(utf8.encode('pass')).toString().toUpperCase();
      final expected = sha256
          .convert(utf8.encode('${inner}SALT_LD'))
          .toString()
          .toUpperCase();
      expect(
        ZteDriver.encodeZtePassword(password: 'pass', ldToken: 'SALT_LD'),
        expected,
      );
    });

    test('falls back to Base64 when LD token is empty', () {
      expect(
        ZteDriver.encodeZtePassword(password: 'pass', ldToken: ''),
        base64Encode(utf8.encode('pass')),
      );
    });

    test('parses ZTE comma-separated SMS timestamps', () {
      final dt = ZteDriver.parseZteDate('26,12,07,14,30,05,+4');
      expect(dt, DateTime(2026, 12, 7, 14, 30, 5));
    });
  });

  group('ZteDriver endpoints', () {
    test('probe verifies ZTE JSON keys and sends Referer header', () async {
      final adapter = _RecordingAdapter((req) {
        expect(req.headers['Referer'], 'http://$gateway/index.html');
        return _jsonResponse({
          'battery_pers': '82',
          'battery_charging': '0',
          'network_type': 'LTE',
        });
      });

      final driver = ZteDriver(httpClientAdapter: adapter);
      expect(await driver.probe(gateway), isTrue);
    });

    test('fetchStatus parses JSON battery, signal, provider, and traffic',
        () async {
      final adapter = _RecordingAdapter((req) {
        return _jsonResponse({
          'battery_pers': '55',
          'battery_charging': '0',
          'signalbar': '5',
          'network_type': 'LTE',
          'network_provider': 'Airtel NG',
          'realtime_rx_bytes': '125829120',
          'realtime_tx_bytes': '15728640',
          'total_rx_bytes': '5368709120',
          'total_tx_bytes': '536870912',
          'sta_count': '2',
          'lte_rsrp': '-84',
          'wa_inner_version': 'BD_MF920U_V1.0',
        });
      });

      final driver = ZteDriver(httpClientAdapter: adapter);
      final status = await driver.fetchStatus(gateway);

      expect(status.battery.percentage, 55);
      expect(status.battery.chargingState, BatteryChargingState.discharging);
      expect(status.signal.bars, 5);
      expect(status.signal.networkGeneration, NetworkGeneration.fourG);
      expect(status.signal.detectedCarrier, CarrierType.airtel);
      expect(status.signal.rsrpDbm, -84);
      expect(status.connectedClientsCount, 2);
      expect(status.sessionDownloadBytes, 125829120);
      expect(status.deviceModel, 'BD_MF920U_V1.0');
    });

    test('fetchRecentSms logs in, decodes UCS-2 hex SMS, and logs out',
        () async {
      final encodedSms = TelemetryFormatters.encodeUcs2Hex(
        'Dear Customer, your data balance is 6.50GB valid till 20/01/2027.',
      );

      final adapter = _RecordingAdapter((req) {
        final cmd = req.queryParameters['cmd']?.toString() ?? '';
        if (cmd.contains('LD')) {
          return _jsonResponse({
            'LD': 'LD_TOKEN_123',
            'RD': 'RD_TOKEN_456',
            'wa_inner_version': 'MF920',
            'cr_version': 'V2',
          });
        }
        if (cmd == 'RD') {
          return _jsonResponse({'RD': 'RD_AFTER_LOGIN'});
        }
        if (cmd == 'sms_data_total') {
          return _jsonResponse({
            'messages': [
              {
                'id': '99',
                'number': 'Airtel',
                'content': encodedSms,
                'date': '26,12,07,09,45,10,+4',
                'tag': '1',
              },
            ],
          });
        }
        if (req.path.contains('goform_set_cmd_process')) {
          return _jsonResponse({'result': '0'});
        }
        return _jsonResponse({});
      });

      final driver = ZteDriver(httpClientAdapter: adapter);
      final sms = await driver.fetchRecentSms(gateway, creds);

      expect(sms, hasLength(1));
      expect(sms.first.sender, 'Airtel');
      expect(sms.first.body, contains('6.50GB'));
      expect(sms.first.isRead, isFalse);

      // Verify LOGIN and LOGOUT were both called
      final postForms = adapter.requests
          .where((r) => r.path.contains('goform_set_cmd_process'))
          .map((r) => (r.data as Map)['goformId'])
          .toList();
      expect(postForms, ['LOGIN', 'LOGOUT']);
    });

    test('sendUssd polls ussd_data_info and decodes UCS-2 hex reply', () async {
      final replyHex = TelemetryFormatters.encodeUcs2Hex(
        'Your current data balance is 14.00GB, expires 28/01/2027.',
      );
      var polls = 0;

      final adapter = _RecordingAdapter((req) {
        final cmd = req.queryParameters['cmd']?.toString() ?? '';
        if (cmd.contains('LD')) {
          return _jsonResponse({'LD': '', 'RD': ''});
        }
        if (cmd == 'ussd_data_info') {
          polls++;
          if (polls == 1) {
            return _jsonResponse({'ussd_data': '', 'ussd_action': '0'});
          }
          return _jsonResponse({'ussd_data': replyHex, 'ussd_action': '1'});
        }
        if (req.path.contains('goform_set_cmd_process')) {
          return _jsonResponse({'result': '0'});
        }
        return _jsonResponse({});
      });

      final driver = ZteDriver(
        httpClientAdapter: adapter,
        ussdPollInterval: const Duration(milliseconds: 5),
        ussdPollTimeout: const Duration(seconds: 2),
      );
      final reply = await driver.sendUssd(gateway, creds, '*323#');
      expect(reply, contains('14.00GB'));
      expect(polls, 2);
    });
  });
}
