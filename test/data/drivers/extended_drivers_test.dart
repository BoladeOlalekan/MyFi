import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymifi/core/constants/carrier_constants.dart';
import 'package:mymifi/data/drivers/alcatel_driver.dart';
import 'package:mymifi/data/drivers/boosteven_driver.dart';
import 'package:mymifi/data/drivers/dlink_driver.dart';
import 'package:mymifi/data/drivers/tplink_driver.dart';
import 'package:mymifi/domain/entities/battery_info.dart';
import 'package:mymifi/domain/entities/mifi_credentials.dart';
import 'package:mymifi/domain/entities/signal_info.dart';

class _MockAdapter implements HttpClientAdapter {
  _MockAdapter(this.handler);
  final ResponseBody Function(RequestOptions) handler;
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

ResponseBody _json(Map<String, dynamic> map, {int status = 200}) =>
    ResponseBody.fromString(
      jsonEncode(map),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );

void main() {
  const creds = MiFiCredentials(username: 'admin', password: 'secret');

  group('AlcatelDriver (/jrd/webapi)', () {
    test('probes and parses GetSystemStatus + ephemeral SMS/Logout', () async {
      final methodsCalled = <String>[];
      final adapter = _MockAdapter((req) {
        final body = jsonDecode(req.data as String) as Map<String, dynamic>;
        final method = body['method'] as String;
        methodsCalled.add(method);

        switch (method) {
          case 'GetSystemStatus':
            return _json({
              'jsonrpc': '2.0',
              'id': '1',
              'result': {
                'bat_cap': 84,
                'chg_state': 0,
                'SignalStrength': 4,
                'NetworkType': 8,
                'NetworkName': 'Airtel NG',
                'TotalConnNum': 3,
                'DeviceName': 'MW42V',
              },
            });
          case 'GetUsageRecord':
            return _json({
              'jsonrpc': '2.0',
              'id': '1',
              'result': {'CurrUseData': 104857600, 'CurrUploadData': 10485760},
            });
          case 'Login':
            return _json({
              'jsonrpc': '2.0',
              'id': '1',
              'result': {'token': 'tcl_tok_123'},
            });
          case 'GetSMSContactList':
            return _json({
              'jsonrpc': '2.0',
              'id': '1',
              'result': {
                'SMSContactList': [
                  {
                    'SMSId': 7,
                    'PhoneNumber': ['Airtel'],
                    'SMSContent': 'Data balance is 6.00GB valid till 20/01/2027',
                    'SMSTime': '2026-12-08 02:00:00',
                    'UnreadCount': 1,
                  },
                ],
              },
            });
          case 'Logout':
            return _json({'jsonrpc': '2.0', 'id': '1', 'result': {}});
          default:
            return _json({'jsonrpc': '2.0', 'id': '1', 'result': {}});
        }
      });

      final driver = AlcatelDriver(httpClientAdapter: adapter);
      expect(await driver.probe('192.168.1.1'), isTrue);

      final status = await driver.fetchStatus('192.168.1.1');
      expect(status.battery.percentage, 84);
      expect(status.battery.chargingState, BatteryChargingState.charging);
      expect(status.signal.detectedCarrier, CarrierType.airtel);
      expect(status.signal.networkGeneration, NetworkGeneration.fourG);
      expect(status.connectedClientsCount, 3);

      final sms = await driver.fetchRecentSms('192.168.1.1', creds);
      expect(sms, hasLength(1));
      expect(sms.first.sender, 'Airtel');
      expect(methodsCalled.last, 'Logout');
    });
  });

  group('TpLinkDriver (/cgi-bin/auth_cgi & web_cgi)', () {
    test('authenticates with MD5 nonce digest, reads status, and logs out',
        () async {
      final actions = <String>[];
      final adapter = _MockAdapter((req) {
        final body = jsonDecode(req.data as String) as Map<String, dynamic>;
        final module = body['module'] as String;
        final action = body['action'] as int;
        actions.add('$module:$action');

        if (module == 'authenticator' && action == 0) {
          return _json({'result': 0, 'nonce': 'abc123'});
        }
        if (module == 'authenticator' && action == 1) {
          expect(
            body['digest'],
            TpLinkDriver.computeDigest('secret', 'abc123'),
          );
          return _json({'result': 0, 'token': 'tp_tok_9'});
        }
        if (module == 'status' && action == 0) {
          if (body['token'] == null) return _json({'result': 1});
          return _json({
            'battery': {'voltage': 62, 'charging': false},
            'wan': {
              'signalStrength': 5,
              'networkType': 7,
              'operatorName': '9mobile',
              'totalStatistics': 52428800,
            },
            'connectedDevices': {'number': 2},
          });
        }
        return _json({'result': 0});
      });

      final driver = TpLinkDriver(httpClientAdapter: adapter);
      expect(await driver.probe('192.168.0.1'), isTrue);

      final status = await driver.fetchStatus('192.168.0.1', credentials: creds);
      expect(status.battery.percentage, 62);
      expect(status.battery.chargingState, BatteryChargingState.discharging);
      expect(status.signal.detectedCarrier, CarrierType.nineMobile);
      expect(status.signal.networkGeneration, NetworkGeneration.fourGPlus);
      expect(status.connectedClientsCount, 2);
      expect(actions.last, 'authenticator:3');
    });
  });

  group('BoostevenDriver (M028T /mark_title.w.xml)', () {
    test('probes and parses XML battery, signal, and operator', () async {
      final adapter = _MockAdapter((req) {
        if (req.uri.path == '/mark_title.w.xml') {
          return ResponseBody.fromString(
            '''
            <status>
              <batt_p>47</batt_p>
              <batt_st>0</batt_st>
              <sig_level>3</sig_level>
              <net_mode>4G LTE</net_mode>
              <oper_name>Glo NG</oper_name>
              <wifi_conn_num>4</wifi_conn_num>
              <rx_bytes>2048000</rx_bytes>
              <tx_bytes>512000</tx_bytes>
              <dev_model>M028T</dev_model>
            </status>
            ''',
            200,
          );
        }
        return ResponseBody.fromString('Not found', 404);
      });

      final driver = BoostevenDriver(httpClientAdapter: adapter);
      expect(await driver.probe('192.168.1.1'), isTrue);

      final status = await driver.fetchStatus('192.168.1.1');
      expect(status.battery.percentage, 47);
      expect(status.signal.bars, 3);
      expect(status.signal.detectedCarrier, CarrierType.glo);
      expect(status.connectedClientsCount, 4);
      expect(status.deviceModel, 'M028T');
    });
  });

  group('DLinkDriver (/dlink/get_status.cgi)', () {
    test('probes and parses JSON status for DWR-932', () async {
      final adapter = _MockAdapter((req) {
        if (req.uri.path == '/dlink/get_status.cgi') {
          return _json({
            'battery_percentage': '91',
            'charging_status': '1',
            'signal_strength': '4',
            'network_type': 'LTE',
            'operator': 'Spectranet',
            'client_count': '1',
            'rx_bytes': '999000',
            'tx_bytes': '111000',
            'model': 'DWR-932C',
          });
        }
        return ResponseBody.fromString('', 404);
      });

      final driver = DLinkDriver(httpClientAdapter: adapter);
      expect(await driver.probe('192.168.0.1'), isTrue);

      final status = await driver.fetchStatus('192.168.0.1');
      expect(status.battery.percentage, 91);
      expect(status.battery.chargingState, BatteryChargingState.charging);
      expect(status.signal.detectedCarrier, CarrierType.spectranet);
      expect(status.deviceModel, 'DWR-932C');
    });
  });
}
