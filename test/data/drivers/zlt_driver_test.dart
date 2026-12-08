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

  group('ZltDriver (/cgi-bin/http.cgi — ZLT M80 PLUS)', () {
    test('formats tz_version and browser title into clean model name', () {
      expect(
        ZltDriver.formatZltModel(tzVersion: 'M80PLUS_4.01.06'),
        'ZLT M80 PLUS',
      );
      expect(
        ZltDriver.formatZltModel(
          browserTitle: 'MTN Broadband 4G MiFi ZLT M80 PLUS',
        ),
        'ZLT M80 PLUS',
      );
    });

    test('computes CGI login hash as sha256(token + password)', () {
      final expected = sha256.convert(utf8.encode('tok99secret')).toString();
      expect(
        ZltDriver.encodeZltCgiPassword(password: 'secret', token: 'tok99'),
        expected,
      );
    });

    test('detects live MTN ZLT M80 PLUS via cmd=1 and parses cmd=3 telemetry',
        () async {
      final adapter = _RecordingAdapter((req) {
        if (req.uri.path == '/cgi-bin/http.cgi') {
          final body = jsonDecode(req.data as String) as Map<String, dynamic>;
          final cmd = body['cmd']?.toString();
          if (cmd == '1') {
            return _json({
              'success': true,
              'cmd': 1,
              'tz_browser_title': 'MTN Broadband 4G MiFi ZLT M80 PLUS',
              'tz_version_type': 'release',
              'need_support_ussd': 'yes',
              'need_support_sms': 'yes',
            });
          }
          if (cmd == '3') {
            return _json({
              'success': true,
              'cmd': 3,
              'modem_main_state': 'modem_init_complete',
              'network_provider': 'MTN NG',
              'show_sim_spn': 'no',
              'web_signal': '1',
              'ppp_status': 'ppp_connected',
              'realtime_tx_bytes': '107035930',
              'realtime_rx_bytes': '111884437',
              'monthly_tx_bytes': '1987517330',
              'monthly_rx_bytes': '6552351659',
              'battery_percentage': '30',
              'battery_exist': '1',
              'power_exist': '1',
              'battery_value': '2',
              'sta_count': '2',
              'm_sta_count': '0',
              'tz_version': 'M80PLUS_4.01.06',
              'network_type': 'LTE',
              'online_time': '1601',
            });
          }
        }
        return ResponseBody.fromString('Not Found', 404);
      });

      final detector = DriverDetector(
        hardwareDrivers: [
          HuaweiHiLinkDriver(httpClientAdapter: adapter),
          ZteDriver(httpClientAdapter: adapter),
          ZltDriver(
            httpClientAdapter: adapter,
            wakeUpRetryDelay: Duration.zero,
          ),
        ],
      );

      final result = await detector.detect(gateway);
      expect(result.driver.driverType, MiFiDriverType.tozedZlt);
      expect(result.initialStatus?.battery.percentage, 30);
      expect(
        result.initialStatus?.battery.chargingState,
        BatteryChargingState.charging,
      );
      expect(result.initialStatus?.signal.bars, 1);
      expect(result.initialStatus?.signal.detectedCarrier, CarrierType.mtn);
      expect(
        result.initialStatus?.signal.networkGeneration,
        NetworkGeneration.fourG,
      );
      expect(result.initialStatus?.connectedClientsCount, 2);
      expect(result.initialStatus?.sessionDownloadBytes, 111884437);
      expect(result.initialStatus?.totalDownloadBytes, 6552351659);
      expect(result.initialStatus?.connectionDurationSeconds, 1601);
      expect(result.initialStatus?.deviceModel, 'ZLT M80 PLUS');
    });

    test('retries sleeping mini_httpd 302 wake-up and Connection refused',
        () async {
      var attempts = 0;
      final adapter = _RecordingAdapter((req) {
        if (req.uri.path == '/cgi-bin/http.cgi') {
          final body = jsonDecode(req.data as String) as Map<String, dynamic>;
          final cmd = body['cmd']?.toString();
          if (cmd == '1') {
            attempts++;
            if (attempts == 1) {
              return ResponseBody.fromString(
                'Redirecting',
                302,
                headers: {
                  'location': ['http://$gateway'],
                },
              );
            }
            if (attempts == 2) {
              throw DioException(
                requestOptions: req,
                type: DioExceptionType.connectionError,
                message: 'Connection refused',
              );
            }
            return _json({
              'success': true,
              'cmd': 1,
              'tz_browser_title': 'MTN Broadband 4G MiFi ZLT M80 PLUS',
            });
          }
          if (cmd == '3') {
            return _json({
              'success': true,
              'cmd': 3,
              'battery_percentage': '64',
              'battery_exist': '1',
              'power_exist': '0',
              'web_signal': '4',
              'network_type': 'LTE',
              'network_provider': 'MTN NG',
              'modem_main_state': 'modem_init_complete',
              'sta_count': '1',
              'tz_version': 'M80PLUS_4.01.06',
            });
          }
        }
        return ResponseBody.fromString('Not Found', 404);
      });

      final driver = ZltDriver(
        httpClientAdapter: adapter,
        wakeUpRetryDelay: Duration.zero,
      );
      final status = await driver.fetchStatus(gateway);
      expect(attempts, 3);
      expect(status.battery.percentage, 64);
      expect(status.battery.chargingState, BatteryChargingState.discharging);
      expect(status.signal.bars, 5);
    });

    test('authenticates with cmd=99 token + cmd=100 SHA-256, reads clients & SMS, and logs out via cmd=101',
        () async {
      const token = 'zlt-token-42';
      const sessionId = 'sid-98765';
      final expectedHash = ZltDriver.encodeZltCgiPassword(
        password: creds.password,
        token: token,
      );
      final smsHex = TelemetryFormatters.encodeUcs2Hex(
        'MTN Data Balance: 12.40GB valid until 30/01/2027.',
      );
      final seenCmds = <String>[];

      final adapter = _RecordingAdapter((req) {
        if (req.uri.path == '/cgi-bin/http.cgi') {
          final body = jsonDecode(req.data as String) as Map<String, dynamic>;
          final cmd = body['cmd'].toString();
          seenCmds.add(cmd);
          switch (cmd) {
            case '1':
              return _json({'success': true, 'cmd': 1, 'tz_browser_title': 'ZLT M80 PLUS'});
            case '99':
              return _json({'success': true, 'cmd': 99, 'token': token});
            case '100':
              expect(body['username'], creds.username);
              expect(body['passwd'], expectedHash);
              return _json({'success': true, 'cmd': 100, 'sessionId': sessionId});
            case '26':
              expect(body['sessionId'], sessionId);
              return _json({
                'success': true,
                'station_list': [
                  {
                    'mac_addr': 'AA:BB:CC:DD:EE:01',
                    'hostname': 'Pixel-8',
                    'ip_addr': '192.168.0.156',
                  },
                ],
              });
            case '25':
              return _json({'success': true, 'lan_station_list': []});
            case '53':
              expect(body['sessionId'], sessionId);
              return _json({
                'success': true,
                'messages': [
                  {
                    'id': '7',
                    'number': 'MTN',
                    'content': smsHex,
                    'date': '26,12,08,09,30,00,+1',
                    'tag': '1',
                  },
                ],
              });
            case '101':
              expect(body['sessionId'], sessionId);
              return _json({'success': true, 'cmd': 101});
          }
        }
        return ResponseBody.fromString('Not Found', 404);
      });

      final driver = ZltDriver(
        httpClientAdapter: adapter,
        wakeUpRetryDelay: Duration.zero,
      );

      final clients = await driver.fetchConnectedClients(gateway, creds);
      expect(clients, hasLength(1));
      expect(clients.first.hostName, 'Pixel-8');
      expect(clients.first.ipAddress, '192.168.0.156');

      final sms = await driver.fetchRecentSms(gateway, creds);
      expect(sms, hasLength(1));
      expect(sms.first.body, contains('12.40GB'));
      expect(sms.first.isRead, isFalse);

      // Verify both ephemeral sessions ended with cmd=101 logout
      expect(seenCmds.where((c) => c == '101').length, 2);
    });

    test('executes CGI USSD via cmd=23 poll (15 -> 16) + cmd=29 decode + cancel + logout',
        () async {
      final replyHex = TelemetryFormatters.encodeUcs2Hex(
        'Your Data Balance is 8.75GB expires 15/01/2027.',
      );
      var pollCount = 0;

      final adapter = _RecordingAdapter((req) {
        if (req.uri.path == '/cgi-bin/http.cgi') {
          final body = jsonDecode(req.data as String) as Map<String, dynamic>;
          final cmd = body['cmd'].toString();
          switch (cmd) {
            case '1':
              return _json({'success': true, 'cmd': 1, 'tz_browser_title': 'ZLT M80 PLUS'});
            case '99':
              return _json({'success': true, 'token': 'tok'});
            case '100':
              return _json({'success': true, 'sessionId': 'sid-ussd'});
            case '23':
              final op = body['USSD_operator']?.toString();
              if (op == 'ussd_cancel' || op == 'ussd_send') {
                return _json({'success': true});
              }
              if (op == 'get_ussd_info') {
                pollCount++;
                return _json({
                  'success': true,
                  'ussd_write_flag': pollCount == 1 ? '15' : '16',
                });
              }
              return _json({'success': true});
            case '29':
              return _json({
                'success': true,
                'ussd_data': replyHex,
                'ussd_action': '1',
              });
            case '101':
              return _json({'success': true});
          }
        }
        return ResponseBody.fromString('Not Found', 404);
      });

      final driver = ZltDriver(
        httpClientAdapter: adapter,
        ussdPollInterval: const Duration(milliseconds: 5),
        ussdPollTimeout: const Duration(seconds: 2),
        wakeUpRetryDelay: Duration.zero,
      );
      final reply = await driver.sendUssd(gateway, creds, '*323*4#');
      expect(reply, contains('8.75GB'));
      expect(pollCount, 2);
    });

    test('maps battery-less ZLT desktop CPE (battery_exist=0) to AC Power (noBattery)',
        () async {
      final adapter = _RecordingAdapter((req) {
        if (req.uri.path == '/cgi-bin/http.cgi') {
          final body = jsonDecode(req.data as String) as Map<String, dynamic>;
          final cmd = body['cmd'].toString();
          if (cmd == '1') {
            return _json({
              'success': true,
              'cmd': 1,
              'tz_browser_title': 'MTN Broadband 4G CPE ZLT S12 PRO',
            });
          }
          if (cmd == '3') {
            return _json({
              'success': true,
              'cmd': 3,
              'battery_exist': '0',
              'is_show_showBattery': 'no',
              'power_exist': '1',
              'battery_percentage': '',
              'web_signal': '4',
              'network_type': 'LTE',
              'network_provider': 'MTN NG',
              'modem_main_state': 'modem_init_complete',
              'sta_count': '4',
              'tz_version': 'S12PRO_2.01.00',
            });
          }
        }
        return ResponseBody.fromString('Not Found', 404);
      });

      final driver = ZltDriver(
        httpClientAdapter: adapter,
        wakeUpRetryDelay: Duration.zero,
      );
      final status = await driver.fetchStatus(gateway);
      expect(status.battery.chargingState, BatteryChargingState.noBattery);
      expect(status.deviceModel, 'ZLT S12 PRO');
      expect(status.connectedClientsCount, 4);
    });
  });
}
