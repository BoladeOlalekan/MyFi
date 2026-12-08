import 'dart:convert';

import 'package:crypto/crypto.dart';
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

/// Hardware driver for TP-Link 4G Mobile Wi-Fi routers
/// (M7000, M7200, M7350, M7450, M7650).
///
/// Uses TP-Link's JSON module/action endpoints (`/cgi-bin/auth_cgi` for nonce +
/// MD5 digest authentication and `/cgi-bin/web_cgi` for status, connected clients,
/// SMS inbox, and USSD actions) with ephemeral single-session serialization.
class TpLinkDriver implements MiFiDriver {
  TpLinkDriver({
    HttpClientAdapter? httpClientAdapter,
    AsyncMutex? sessionMutex,
    bool allowLoopbackForTests = false,
  })  : _httpClientAdapter = httpClientAdapter,
        _sessionMutex = sessionMutex ?? AsyncMutex(),
        _allowLoopbackForTests = allowLoopbackForTests;

  final HttpClientAdapter? _httpClientAdapter;
  final AsyncMutex _sessionMutex;
  final bool _allowLoopbackForTests;

  static const _authPath = '/cgi-bin/auth_cgi';
  static const _webPath = '/cgi-bin/web_cgi';

  @override
  MiFiDriverType get driverType => MiFiDriverType.tpLink;

  @override
  Future<bool> probe(String gatewayIp) async {
    final client = _newClient();
    try {
      final res = await client.dio.post<String>(
        'http://$gatewayIp$_authPath',
        data: jsonEncode({'module': 'authenticator', 'action': 0}),
        options: _jsonHeaders(gatewayIp),
      );
      if (res.statusCode != 200 || res.data == null) return false;
      final map = _tryDecode(res.data!);
      return map != null &&
          (map.containsKey('nonce') || map.containsKey('result'));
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
      // Try unauthenticated status first; TP-Link typically requires auth token
      final anonRes = await _postModule(
        client.dio,
        gatewayIp,
        module: 'status',
        action: 0,
      );
      if (anonRes != null &&
          (anonRes.containsKey('battery') || anonRes.containsKey('wan'))) {
        return _parseStatusMap(gatewayIp, anonRes);
      }

      if (credentials == null || credentials.isEmpty) {
        throw const MiFiAuthException(
          message: 'TP-Link MiFi requires admin password to read telemetry.',
          requiresCredentials: true,
        );
      }
      return _withAuthenticatedSession(
        gatewayIp,
        credentials,
        (dio, token) async {
          final statusMap = await _postModule(
            dio,
            gatewayIp,
            module: 'status',
            action: 0,
            token: token,
          );
          if (statusMap == null) {
            throw const MiFiProtocolException(
              'TP-Link status module returned an empty response.',
            );
          }
          return _parseStatusMap(gatewayIp, statusMap);
        },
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
      await _withAuthenticatedSession(gatewayIp, creds, (_, __) async => true);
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
    return _withAuthenticatedSession(gatewayIp, creds, (dio, token) async {
      final map = await _postModule(
        dio,
        gatewayIp,
        module: 'connectedDevices',
        action: 0,
        token: token,
      );
      final raw = map?['connectedList'];
      if (raw is! List) return const [];

      final clients = <ConnectedClient>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final mac = (item['mac'] ?? '').toString().trim();
        if (mac.isEmpty) continue;
        final name = (item['name'] ?? '').toString().trim();
        final ip = (item['ip'] ?? '').toString().trim();
        clients.add(
          ConnectedClient(
            macAddress: mac,
            hostName: name.isEmpty ? null : name,
            ipAddress: ip.isEmpty ? null : ip,
          ),
        );
      }
      return clients;
    });
  }

  @override
  Future<List<SmsMessage>> fetchRecentSms(
    String gatewayIp,
    MiFiCredentials creds, {
    int count = 20,
  }) {
    return _withAuthenticatedSession(gatewayIp, creds, (dio, token) async {
      final map = await _postModule(
        dio,
        gatewayIp,
        module: 'message',
        action: 2,
        extra: {'pageNumber': 1, 'amountPerPage': count, 'box': 0},
        token: token,
      );
      final raw = map?['messageList'];
      if (raw is! List) return const [];

      final list = <SmsMessage>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final id = (item['index'] ?? '').toString();
        final sender = (item['from'] ?? 'Unknown').toString();
        final body = (item['content'] ?? '').toString();
        final time = (item['receivedTime'] ?? '').toString();
        final unread = item['unread'] == true || item['unread'] == 1;
        list.add(
          SmsMessage(
            id: id.isEmpty ? '${sender}_${time.hashCode}' : id,
            sender: sender,
            body: body,
            receivedAt:
                DateTime.tryParse(time.replaceFirst(' ', 'T')) ??
                    DateTime.now(),
            isRead: !unread,
          ),
        );
      }
      return list;
    });
  }

  @override
  Future<String> sendUssd(
    String gatewayIp,
    MiFiCredentials creds,
    String ussdCode,
  ) {
    return _withAuthenticatedSession(gatewayIp, creds, (dio, token) async {
      final res = await _postModule(
        dio,
        gatewayIp,
        module: 'ussd',
        action: 1,
        extra: {'ussdCode': ussdCode},
        token: token,
      );
      final reply = (res?['ussdReply'] ?? res?['content'] ?? '').toString().trim();
      if (reply.isEmpty) {
        throw const UssdUnsupportedException(
          detail: 'TP-Link USSD module returned empty reply',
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
    return _withAuthenticatedSession(gatewayIp, creds, (dio, token) async {
      final res = await _postModule(
        dio,
        gatewayIp,
        module: 'message',
        action: 3,
        extra: {
          'sendMessage': {
            'to': recipient,
            'textContent': body,
          },
        },
        token: token,
      );
      if (res == null || (res['result'] != null && res['result'] != 0)) {
        throw const MiFiProtocolException('TP-Link router failed to send SMS.');
      }
    });
  }

  @override
  Future<void> logout(String gatewayIp) async {
    final client = _newClient();
    try {
      await client.dio.post<String>(
        'http://$gatewayIp$_authPath',
        data: jsonEncode({'module': 'authenticator', 'action': 3}),
        options: _jsonHeaders(gatewayIp),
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
      final res = await client.dio.post<String>(
        'http://$gatewayIp$_authPath',
        data: jsonEncode({'module': 'authenticator', 'action': 0}),
        options: _jsonHeaders(gatewayIp),
      );
      buffer.writeln('POST $_authPath -> HTTP ${res.statusCode}');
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

  // ---------------------------------------------------------------------------
  // Internal TP-Link helpers
  // ---------------------------------------------------------------------------

  ({Dio dio}) _newClient() {
    final created = MiFiHttpClientFactory.create(
      adapter: _httpClientAdapter,
      allowLoopbackForTests: _allowLoopbackForTests,
    );
    return (dio: created.dio);
  }

  static String computeDigest(String password, String nonce) {
    return md5.convert(utf8.encode('$password:$nonce')).toString();
  }

  Future<T> _withAuthenticatedSession<T>(
    String gatewayIp,
    MiFiCredentials creds,
    Future<T> Function(Dio dio, String token) action,
  ) {
    return _sessionMutex.synchronized(() async {
      final client = _newClient();
      String? token;
      try {
        final nonceRes = await client.dio.post<String>(
          'http://$gatewayIp$_authPath',
          data: jsonEncode({'module': 'authenticator', 'action': 0}),
          options: _jsonHeaders(gatewayIp),
        );
        final nonceMap = _tryDecode(nonceRes.data ?? '');
        final nonce = (nonceMap?['nonce'] ?? '').toString();
        if (nonce.isEmpty) {
          throw const MiFiAuthException(
            message: 'TP-Link router did not provide an authentication nonce.',
          );
        }

        final digest = computeDigest(creds.password, nonce);
        final authRes = await client.dio.post<String>(
          'http://$gatewayIp$_authPath',
          data: jsonEncode({
            'module': 'authenticator',
            'action': 1,
            'digest': digest,
          }),
          options: _jsonHeaders(gatewayIp),
        );
        final authMap = _tryDecode(authRes.data ?? '');
        final result = authMap?['result'];
        token = authMap?['token']?.toString();
        if (result != 0 || token == null || token.isEmpty) {
          throw const MiFiAuthException(
            message: 'Invalid TP-Link admin password.',
          );
        }

        return await action(client.dio, token);
      } on DioException catch (e) {
        throw _mapDioError(e, gatewayIp);
      } finally {
        if (token != null) {
          try {
            await client.dio.post<String>(
              'http://$gatewayIp$_authPath',
              data: jsonEncode({
                'token': token,
                'module': 'authenticator',
                'action': 3,
              }),
              options: _jsonHeaders(gatewayIp),
            );
          } catch (_) {}
        }
        client.dio.close();
      }
    });
  }

  Future<Map<String, dynamic>?> _postModule(
    Dio dio,
    String gatewayIp, {
    required String module,
    required int action,
    String? token,
    Map<String, dynamic>? extra,
  }) async {
    final res = await dio.post<String>(
      'http://$gatewayIp$_webPath',
      data: jsonEncode({
        if (token != null) 'token': token,
        'module': module,
        'action': action,
        ...?extra,
      }),
      options: _jsonHeaders(gatewayIp),
    );
    if (res.statusCode != 200 || res.data == null) return null;
    return _tryDecode(res.data!);
  }

  MiFiStatus _parseStatusMap(String gatewayIp, Map<String, dynamic> map) {
    final batteryMap = map['battery'] is Map
        ? Map<String, dynamic>.from(map['battery'] as Map)
        : const <String, dynamic>{};
    final wanMap = map['wan'] is Map
        ? Map<String, dynamic>.from(map['wan'] as Map)
        : const <String, dynamic>{};
    final devMap = map['connectedDevices'] is Map
        ? Map<String, dynamic>.from(map['connectedDevices'] as Map)
        : const <String, dynamic>{};

    final pct =
        int.tryParse((batteryMap['voltage'] ?? batteryMap['percent'] ?? '0')
                .toString()) ??
            0;
    final charging =
        batteryMap['charging'] == true || batteryMap['charging'] == 1;
    final chargingState = charging
        ? (pct >= 100
            ? BatteryChargingState.full
            : BatteryChargingState.charging)
        : BatteryChargingState.discharging;

    final bars =
        int.tryParse((wanMap['signalStrength'] ?? '0').toString()) ?? 0;
    final netCode =
        int.tryParse((wanMap['networkType'] ?? '0').toString()) ?? 0;
    final operatorName = (wanMap['operatorName'] ?? '').toString().trim();
    final totalStats =
        int.tryParse((wanMap['totalStatistics'] ?? '0').toString()) ?? 0;
    final clients =
        int.tryParse((devMap['number'] ?? '0').toString()) ?? 0;

    return MiFiStatus(
      battery: BatteryInfo(
        percentage: pct.clamp(0, 100),
        chargingState: chargingState,
      ),
      signal: SignalInfo(
        bars: bars.clamp(0, 5),
        networkGeneration: switch (netCode) {
          0 => NetworkGeneration.noService,
          1 || 2 => NetworkGeneration.twoG,
          3 || 4 || 5 => NetworkGeneration.threeG,
          6 => NetworkGeneration.fourG,
          7 => NetworkGeneration.fourGPlus,
          8 => NetworkGeneration.fiveG,
          _ => NetworkGeneration.unknown,
        },
        operatorName: operatorName.isEmpty ? null : operatorName,
        detectedCarrier:
            CarrierType.detectFromOperator(operatorName: operatorName),
      ),
      connectedClientsCount: clients,
      sessionDownloadBytes: totalStats,
      sessionUploadBytes: 0,
      gatewayIp: gatewayIp,
      deviceModel: 'TP-Link Mobile Wi-Fi',
      fetchedAt: DateTime.now(),
    );
  }

  static Options _jsonHeaders(String gatewayIp) => Options(
        headers: {
          'Referer': 'http://$gatewayIp/',
          'Origin': 'http://$gatewayIp',
          'Content-Type': 'application/json; charset=UTF-8',
        },
      );

  static Map<String, dynamic>? _tryDecode(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return null;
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
