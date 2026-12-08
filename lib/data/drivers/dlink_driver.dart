import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/constants/carrier_constants.dart';
import '../../core/errors/mifi_exceptions.dart';
import '../../core/utils/async_mutex.dart';
import '../../core/utils/formatters.dart';
import '../../domain/entities/battery_info.dart';
import '../../domain/entities/connected_client.dart';
import '../../domain/entities/mifi_credentials.dart';
import '../../domain/entities/mifi_profile.dart';
import '../../domain/entities/mifi_status.dart';
import '../../domain/entities/signal_info.dart';
import '../../domain/entities/sms_message.dart';
import 'mifi_driver.dart';

/// Hardware driver for D-Link Mobile Wi-Fi routers (DWR-932, DWR-932C, DWR-933).
///
/// Communicates with `/dlink/get_status.cgi` and `/cgi-bin/qcmap_web_cgi` JSON
/// endpoints with ephemeral login -> execute -> logout serialization.
class DLinkDriver implements MiFiDriver {
  DLinkDriver({
    HttpClientAdapter? httpClientAdapter,
    AsyncMutex? sessionMutex,
    bool allowLoopbackForTests = false,
  })  : _httpClientAdapter = httpClientAdapter,
        _sessionMutex = sessionMutex ?? AsyncMutex(),
        _allowLoopbackForTests = allowLoopbackForTests;

  final HttpClientAdapter? _httpClientAdapter;
  final AsyncMutex _sessionMutex;
  final bool _allowLoopbackForTests;

  static const _statusPath = '/dlink/get_status.cgi';
  static const _cgiPath = '/cgi-bin/qcmap_web_cgi';

  @override
  MiFiDriverType get driverType => MiFiDriverType.dLink;

  @override
  Future<bool> probe(String gatewayIp) async {
    final client = _newClient();
    try {
      final res = await client.dio.get<String>('http://$gatewayIp$_statusPath');
      if (res.statusCode != 200 || res.data == null) return false;
      final map = _tryJson(res.data!);
      return map != null &&
          (map.containsKey('battery_percentage') ||
              map.containsKey('signal_strength') ||
              map.containsKey('network_type'));
    } catch (_) {
      return false;
    } finally {
      client.dio.close();
    }
  }

  @override
  Future<MiFiStatus> fetchStatus(
    String gatewayIp, {
    MiFiCredentials? credentials,
  }) async {
    final client = _newClient();
    try {
      final res = await client.dio.get<String>('http://$gatewayIp$_statusPath');
      final map = _tryJson(res.data ?? '');
      if (map == null) {
        throw const MiFiProtocolException(
          'Unexpected JSON response from D-Link router.',
        );
      }

      final pct = int.tryParse((map['battery_percentage'] ?? '0').toString()) ?? 0;
      final chgRaw = (map['charging_status'] ?? '').toString().toLowerCase();
      final chargingState = switch (chgRaw) {
        '1' || 'charging' || 'true' => pct >= 100
            ? BatteryChargingState.full
            : BatteryChargingState.charging,
        '2' || 'full' => BatteryChargingState.full,
        '0' || 'discharging' || 'false' => BatteryChargingState.discharging,
        _ => BatteryChargingState.unknown,
      };

      final bars = int.tryParse((map['signal_strength'] ?? '0').toString()) ?? 0;
      final netRaw = (map['network_type'] ?? '').toString().toUpperCase();
      final operatorName = (map['operator'] ?? '').toString().trim();
      final clients = int.tryParse((map['client_count'] ?? '0').toString()) ?? 0;
      final rx = int.tryParse((map['rx_bytes'] ?? '0').toString()) ?? 0;
      final tx = int.tryParse((map['tx_bytes'] ?? '0').toString()) ?? 0;
      final model = (map['model'] ?? 'D-Link DWR').toString().trim();

      return MiFiStatus(
        battery: BatteryInfo(
          percentage: pct.clamp(0, 100),
          chargingState: chargingState,
        ),
        signal: SignalInfo(
          bars: bars.clamp(0, 5),
          networkGeneration: netRaw.contains('5G')
              ? NetworkGeneration.fiveG
              : (netRaw.contains('LTE') || netRaw.contains('4G'))
                  ? NetworkGeneration.fourG
                  : (netRaw.contains('3G') || netRaw.contains('WCDMA'))
                      ? NetworkGeneration.threeG
                      : netRaw.contains('2G')
                          ? NetworkGeneration.twoG
                          : NetworkGeneration.unknown,
          operatorName: operatorName.isEmpty ? null : operatorName,
          detectedCarrier:
              CarrierType.detectFromOperator(operatorName: operatorName),
        ),
        connectedClientsCount: clients,
        sessionDownloadBytes: rx,
        sessionUploadBytes: tx,
        gatewayIp: gatewayIp,
        deviceModel: model,
        fetchedAt: DateTime.now(),
      );
    } on DioException catch (e) {
      throw _mapDioError(e, gatewayIp);
    } finally {
      client.dio.close();
    }
  }

  @override
  Future<bool> verifyCredentials(
    String gatewayIp,
    MiFiCredentials creds,
  ) async {
    try {
      await _withAuthenticatedSession(gatewayIp, creds, (_) async => true);
      return true;
    } on MiFiAuthException {
      return false;
    }
  }

  @override
  Future<List<ConnectedClient>> fetchConnectedClients(
    String gatewayIp,
    MiFiCredentials creds,
  ) {
    return _withAuthenticatedSession(gatewayIp, creds, (dio) async {
      final res = await dio.post<String>(
        'http://$gatewayIp$_cgiPath',
        data: {'Page': 'GetConnectedDevices'},
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      final map = _tryJson(res.data ?? '');
      final raw = map?['devices'];
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map(
            (e) => ConnectedClient(
              macAddress: (e['mac'] ?? '').toString(),
              hostName: (e['name'] ?? '').toString().isEmpty
                  ? null
                  : (e['name']).toString(),
              ipAddress: (e['ip'] ?? '').toString().isEmpty
                  ? null
                  : (e['ip']).toString(),
            ),
          )
          .where((c) => c.macAddress.isNotEmpty)
          .toList();
    });
  }

  @override
  Future<List<SmsMessage>> fetchRecentSms(
    String gatewayIp,
    MiFiCredentials creds, {
    int count = 20,
  }) {
    return _withAuthenticatedSession(gatewayIp, creds, (dio) async {
      final res = await dio.post<String>(
        'http://$gatewayIp$_cgiPath',
        data: {'Page': 'GetSMSList', 'Count': '$count'},
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      final map = _tryJson(res.data ?? '');
      final raw = map?['messages'];
      if (raw is! List) return const [];
      return raw.whereType<Map>().map((e) {
        final sender = (e['sender'] ?? 'Unknown').toString();
        final date = (e['date'] ?? '').toString();
        return SmsMessage(
          id: (e['id'] ?? '${sender}_${date.hashCode}').toString(),
          sender: sender,
          body: (e['body'] ?? e['content'] ?? '').toString(),
          receivedAt:
              DateTime.tryParse(date.replaceFirst(' ', 'T')) ?? DateTime.now(),
        );
      }).toList();
    });
  }

  @override
  Future<String> sendUssd(
    String gatewayIp,
    MiFiCredentials creds,
    String ussdCode,
  ) {
    return _withAuthenticatedSession(gatewayIp, creds, (dio) async {
      final res = await dio.post<String>(
        'http://$gatewayIp$_cgiPath',
        data: {'Page': 'SendUSSD', 'Code': ussdCode},
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      final map = _tryJson(res.data ?? '');
      final reply = (map?['reply'] ?? '').toString().trim();
      if (reply.isEmpty) {
        throw const UssdUnsupportedException(
          detail: 'D-Link USSD returned empty reply',
        );
      }
      return reply;
    });
  }

  @override
  Future<void> sendSms(
    String gatewayIp,
    MiFiCredentials creds,
    String recipient,
    String body,
  ) {
    return _withAuthenticatedSession(gatewayIp, creds, (dio) async {
      await dio.post<String>(
        'http://$gatewayIp$_cgiPath',
        data: {'Page': 'SendSMS', 'Number': recipient, 'Body': body},
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
    });
  }

  @override
  Future<void> logout(String gatewayIp) async {
    final client = _newClient();
    try {
      await client.dio.post<String>(
        'http://$gatewayIp$_cgiPath',
        data: {'Page': 'Logout'},
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
    } catch (_) {
    } finally {
      client.dio.close();
    }
  }

  @override
  Future<String> runDiagnosticProbe(String gatewayIp) async {
    final client = _newClient();
    final buffer = StringBuffer();
    try {
      final res = await client.dio.get<String>('http://$gatewayIp$_statusPath');
      buffer.writeln('GET $_statusPath -> HTTP ${res.statusCode}');
      buffer.writeln(TelemetryFormatters.redactSensitiveText(res.data ?? ''));
    } catch (e) {
      buffer.writeln(
        'Probe failed: ${TelemetryFormatters.redactSensitiveText(e.toString())}',
      );
    } finally {
      client.dio.close();
    }
    return TelemetryFormatters.redactSensitiveText(buffer.toString());
  }

  ({Dio dio}) _newClient() {
    final created = MiFiHttpClientFactory.create(
      adapter: _httpClientAdapter,
      allowLoopbackForTests: _allowLoopbackForTests,
    );
    return (dio: created.dio);
  }

  Future<T> _withAuthenticatedSession<T>(
    String gatewayIp,
    MiFiCredentials creds,
    Future<T> Function(Dio dio) action,
  ) {
    return _sessionMutex.synchronized(() async {
      final client = _newClient();
      var loggedIn = false;
      try {
        final res = await client.dio.post<String>(
          'http://$gatewayIp$_cgiPath',
          data: {
            'Page': 'Login',
            'Username': creds.username,
            'Password': creds.password,
          },
          options: Options(contentType: Headers.formUrlEncodedContentType),
        );
        final map = _tryJson(res.data ?? '');
        if (map?['result'] != '0' &&
            map?['result'] != 0 &&
            map?['result'] != 'success') {
          throw const MiFiAuthException(
            message: 'Invalid D-Link admin password.',
          );
        }
        loggedIn = true;
        return await action(client.dio);
      } on DioException catch (e) {
        throw _mapDioError(e, gatewayIp);
      } finally {
        if (loggedIn) {
          try {
            await client.dio.post<String>(
              'http://$gatewayIp$_cgiPath',
              data: {'Page': 'Logout'},
              options: Options(contentType: Headers.formUrlEncodedContentType),
            );
          } catch (_) {}
        }
        client.dio.close();
      }
    });
  }

  static Map<String, dynamic>? _tryJson(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final d = jsonDecode(raw);
      return d is Map ? Map<String, dynamic>.from(d) : null;
    } catch (_) {
      return null;
    }
  }

  static MiFiException _mapDioError(DioException e, String gatewayIp) {
    if (e.error is MiFiException) return e.error as MiFiException;
    return GatewayUnreachableException(
      gatewayIp: gatewayIp,
      detail: e.type.name,
    );
  }
}
