import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:xml/xml.dart';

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

/// Hardware driver for Shanghai Boosteven / Spreadtrum / Marvell / ASR portable
/// 4G MiFi routers (M028T, L02H, M022T, MTN/Glo Universal 4G MiFi, Notel).
///
/// Reads unauthenticated XML telemetry from `/mark_title.w.xml` and handles
/// authenticated actions (SMS, USSD, connected clients) via `/cgi-bin/web.cgi`
/// inside an ephemeral serialized session.
class BoostevenDriver implements MiFiDriver {
  BoostevenDriver({
    HttpClientAdapter? httpClientAdapter,
    AsyncMutex? sessionMutex,
    bool allowLoopbackForTests = false,
  })  : _httpClientAdapter = httpClientAdapter,
        _sessionMutex = sessionMutex ?? AsyncMutex(),
        _allowLoopbackForTests = allowLoopbackForTests;

  final HttpClientAdapter? _httpClientAdapter;
  final AsyncMutex _sessionMutex;
  final bool _allowLoopbackForTests;

  static const _statusXmlPath = '/mark_title.w.xml';
  static const _cgiPath = '/cgi-bin/web.cgi';

  @override
  MiFiDriverType get driverType => MiFiDriverType.boosteven;

  @override
  Future<bool> probe(String gatewayIp) async {
    final client = _newClient();
    try {
      final res = await client.dio.get<String>(
        'http://$gatewayIp$_statusXmlPath',
      );
      if (res.statusCode != 200 || res.data == null) return false;
      final doc = _tryParseXml(res.data!);
      if (doc == null) return false;
      return _tag(doc, 'batt_p') != null ||
          _tag(doc, 'sig_level') != null ||
          _tag(doc, 'oper_name') != null ||
          _tag(doc, 'net_mode') != null;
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
      final res = await client.dio.get<String>(
        'http://$gatewayIp$_statusXmlPath',
      );
      final doc = _tryParseXml(res.data ?? '');
      if (doc == null) {
        throw const MiFiProtocolException(
          'Unexpected XML response from Boosteven / M028T router.',
        );
      }

      final battP = int.tryParse(_tag(doc, 'batt_p') ?? '') ?? 0;
      final battSt = (_tag(doc, 'batt_st') ?? '').trim();
      final sig = int.tryParse(_tag(doc, 'sig_level') ?? '') ?? 0;
      final netMode = (_tag(doc, 'net_mode') ?? '').trim();
      final operatorName = (_tag(doc, 'oper_name') ?? '').trim();
      final wifiUsers = int.tryParse(_tag(doc, 'wifi_conn_num') ?? '') ?? 0;
      final rx = int.tryParse(_tag(doc, 'rx_bytes') ?? '') ?? 0;
      final tx = int.tryParse(_tag(doc, 'tx_bytes') ?? '') ?? 0;
      final model = (_tag(doc, 'dev_model') ?? 'M028T 4G MiFi').trim();

      final chargingState = switch (battSt) {
        '1' || 'charging' => battP >= 100
            ? BatteryChargingState.full
            : BatteryChargingState.charging,
        '2' || 'full' => BatteryChargingState.full,
        '0' || 'discharging' => BatteryChargingState.discharging,
        _ => BatteryChargingState.unknown,
      };

      return MiFiStatus(
        battery: BatteryInfo(
          percentage: battP.clamp(0, 100),
          chargingState: chargingState,
        ),
        signal: SignalInfo(
          bars: sig.clamp(0, 5),
          networkGeneration: _parseNetMode(netMode),
          operatorName: operatorName.isEmpty ? null : operatorName,
          detectedCarrier:
              CarrierType.detectFromOperator(operatorName: operatorName),
        ),
        connectedClientsCount: wifiUsers,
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
      final res = await dio.get<String>(
        'http://$gatewayIp$_cgiPath',
        queryParameters: {'action': 'get_sta_list'},
      );
      final map = _tryJson(res.data ?? '');
      final raw = map?['sta_list'];
      if (raw is! List) return const [];

      return raw
          .whereType<Map>()
          .map(
            (e) => ConnectedClient(
              macAddress: (e['mac'] ?? '').toString(),
              hostName: (e['hostname'] ?? '').toString().isEmpty
                  ? null
                  : (e['hostname']).toString(),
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
      final res = await dio.get<String>(
        'http://$gatewayIp$_cgiPath',
        queryParameters: {'action': 'sms_list', 'count': '$count'},
      );
      final map = _tryJson(res.data ?? '');
      final raw = map?['messages'];
      if (raw is! List) return const [];

      return raw.whereType<Map>().map((e) {
        final sender = (e['sender'] ?? e['phone'] ?? 'Unknown').toString();
        final body = TelemetryFormatters.decodeUcs2Hex(
          (e['content'] ?? '').toString(),
        );
        final rawDate = (e['date'] ?? '').toString();
        return SmsMessage(
          id: (e['id'] ?? '${sender}_${rawDate.hashCode}').toString(),
          sender: sender,
          body: body,
          receivedAt: DateTime.tryParse(rawDate.replaceFirst(' ', 'T')) ??
              DateTime.now(),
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
        data: {'action': 'ussd_send', 'code': ussdCode},
        options: Options(contentType: Headers.formUrlEncodedContentType),
      );
      final map = _tryJson(res.data ?? '');
      final reply = (map?['reply'] ?? map?['content'] ?? '').toString().trim();
      if (reply.isEmpty) {
        throw const UssdUnsupportedException(
          detail: 'Boosteven / M028T USSD returned empty response',
        );
      }
      return TelemetryFormatters.decodeUcs2Hex(reply);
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
        data: {'action': 'sms_send', 'phone': recipient, 'content': body},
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
        data: {'action': 'logout'},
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
      final res = await client.dio.get<String>(
        'http://$gatewayIp$_statusXmlPath',
      );
      buffer.writeln('GET $_statusXmlPath -> HTTP ${res.statusCode}');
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
        final loginRes = await client.dio.post<String>(
          'http://$gatewayIp$_cgiPath',
          data: {
            'action': 'login',
            'username': creds.username,
            'password': base64Encode(utf8.encode(creds.password)),
          },
          options: Options(contentType: Headers.formUrlEncodedContentType),
        );
        final map = _tryJson(loginRes.data ?? '');
        final ok = map?['result'] == '0' ||
            map?['result'] == 0 ||
            map?['result'] == 'ok' ||
            (loginRes.data ?? '').contains('OK');
        if (!ok) {
          throw const MiFiAuthException(
            message: 'Invalid Boosteven / M028T admin password.',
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
              data: {'action': 'logout'},
              options: Options(contentType: Headers.formUrlEncodedContentType),
            );
          } catch (_) {}
        }
        client.dio.close();
      }
    });
  }

  static XmlDocument? _tryParseXml(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      return XmlDocument.parse(raw);
    } catch (_) {
      return null;
    }
  }

  static String? _tag(XmlDocument doc, String name) {
    final nodes = doc.findAllElements(name);
    if (nodes.isEmpty) return null;
    final text = nodes.first.innerText.trim();
    return text.isEmpty ? null : text;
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

  static NetworkGeneration _parseNetMode(String raw) {
    final u = raw.toUpperCase();
    if (u.contains('5G')) return NetworkGeneration.fiveG;
    if (u.contains('4G+') || u.contains('LTE+')) return NetworkGeneration.fourGPlus;
    if (u.contains('4G') || u.contains('LTE')) return NetworkGeneration.fourG;
    if (u.contains('3G') || u.contains('WCDMA') || u.contains('HSPA')) {
      return NetworkGeneration.threeG;
    }
    if (u.contains('2G') || u.contains('GSM')) return NetworkGeneration.twoG;
    return NetworkGeneration.unknown;
  }

  static MiFiException _mapDioError(DioException e, String gatewayIp) {
    if (e.error is MiFiException) return e.error as MiFiException;
    return GatewayUnreachableException(
      gatewayIp: gatewayIp,
      detail: e.type.name,
    );
  }
}
