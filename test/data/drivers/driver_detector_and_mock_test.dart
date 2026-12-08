import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymifi/core/constants/carrier_constants.dart';
import 'package:mymifi/core/errors/mifi_exceptions.dart';
import 'package:mymifi/core/network/gateway_detector.dart';
import 'package:mymifi/data/drivers/driver_detector.dart';
import 'package:mymifi/data/drivers/huawei_hilink_driver.dart';
import 'package:mymifi/data/drivers/zte_driver.dart';
import 'package:mymifi/domain/entities/mifi_profile.dart';
import 'package:mymifi/domain/usecases/auto_detect_mifi.dart';

class _FnAdapter implements HttpClientAdapter {
  _FnAdapter(this.fn);
  final ResponseBody Function(RequestOptions) fn;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      fn(options);
}

class _SlowAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    await Future<void>.delayed(const Duration(seconds: 5));
    return ResponseBody.fromString('', 404);
  }
}

class _FixedGateway extends GatewayDetector {
  @override
  Future<WifiNetworkSnapshot> getCurrentNetwork() async =>
      const WifiNetworkSnapshot(
        isConnectedToWifi: true,
        ssid: 'Slow_MiFi',
        gatewayIp: '192.168.0.1',
      );
}

void main() {
  group('DriverDetector', () {
    test('detects ZTE router when Huawei probe fails and ZTE probe succeeds',
        () async {
      final adapter = _FnAdapter((req) {
        if (req.path.contains('goform_get_cmd_process')) {
          return ResponseBody.fromString(
            jsonEncode({
              'battery_pers': '90',
              'battery_charging': '0',
              'signalbar': '4',
              'network_type': 'LTE',
              'network_provider': 'Glo NG',
              'sta_count': '1',
            }),
            200,
          );
        }
        return ResponseBody.fromString('Not Found', 404);
      });

      final detector = DriverDetector(
        hardwareDrivers: [
          HuaweiHiLinkDriver(httpClientAdapter: adapter),
          ZteDriver(httpClientAdapter: adapter),
        ],
      );

      final result = await detector.detect('192.168.0.1');
      expect(result.driver.driverType, MiFiDriverType.zte);
      expect(result.initialStatus?.signal.detectedCarrier, CarrierType.glo);
      expect(result.initialStatus?.battery.percentage, 90);
    });

    test('detects Huawei HiLink router when SesTokInfo succeeds', () async {
      final adapter = _FnAdapter((req) {
        if (req.uri.path == '/api/webserver/SesTokInfo') {
          return ResponseBody.fromString(
            '<response><SesInfo>SessionID=s1</SesInfo><TokInfo>t1</TokInfo></response>',
            200,
          );
        }
        if (req.uri.path == '/api/monitoring/status') {
          return ResponseBody.fromString(
            '<response><BatteryPercent>76</BatteryPercent><BatteryStatus>0</BatteryStatus><SignalIcon>4</SignalIcon><CurrentNetworkType>19</CurrentNetworkType><CurrentWifiUser>2</CurrentWifiUser></response>',
            200,
          );
        }
        if (req.uri.path == '/api/net/current-plmn') {
          return ResponseBody.fromString(
            '<response><FullName>MTN-NG</FullName><Numeric>62130</Numeric></response>',
            200,
          );
        }
        return ResponseBody.fromString('', 404);
      });

      final detector = DriverDetector(
        hardwareDrivers: [
          HuaweiHiLinkDriver(httpClientAdapter: adapter),
          ZteDriver(httpClientAdapter: adapter),
        ],
      );

      final result = await detector.detect('192.168.8.1');
      expect(result.driver.driverType, MiFiDriverType.huaweiHiLink);
      expect(result.initialStatus?.signal.detectedCarrier, CarrierType.mtn);
      expect(result.initialStatus?.battery.percentage, 76);
    });

    test('throws UnsupportedHardwareException when no driver matches',
        () async {
      final adapter = _FnAdapter((_) => ResponseBody.fromString('', 404));
      final detector = DriverDetector(
        hardwareDrivers: [
          HuaweiHiLinkDriver(httpClientAdapter: adapter),
          ZteDriver(httpClientAdapter: adapter),
        ],
      );

      await expectLater(
        () => detector.detect('192.168.1.1'),
        throwsA(isA<UnsupportedHardwareException>()),
      );
    });

    test('AutoDetectMiFi enforces bounded timeout and throws DiscoveryTimeoutException',
        () async {
      final slow = _SlowAdapter();
      final useCase = AutoDetectMiFi(
        gatewayDetector: _FixedGateway(),
        driverDetector: DriverDetector(
          hardwareDrivers: [
            HuaweiHiLinkDriver(httpClientAdapter: slow),
            ZteDriver(httpClientAdapter: slow),
          ],
        ),
        timeout: const Duration(milliseconds: 80),
      );

      await expectLater(
        () => useCase.discover(),
        throwsA(isA<DiscoveryTimeoutException>()),
      );
    });
  });
}
