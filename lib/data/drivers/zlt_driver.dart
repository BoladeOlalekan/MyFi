import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../core/constants/carrier_constants.dart';
import '../../core/constants/network_constants.dart';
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
import 'zte_driver.dart';

/// Hardware driver for Tozed Kangwei / ZLT 4G MiFi & CPE routers
/// (e.g., MTN Broadband 4G MiFi ZLT M80 PLUS, ZLT M30 / M30S / M60 / S10G / S20).
///
/// Communicates with `/reqproc/proc_get` and `/reqproc/proc_post` (the backend
/// powering `#index_status` SPA portals), supports username + password auth
/// across Base64, `random_login` SHA-256 nonce, and `LD`/`RD` salted variants,
/// decodes UCS-2 hex SMS/USSD bodies, and enforces ephemeral login -> logout
/// serialization via [AsyncMutex].
class ZltDriver implements MiFiDriver {
  ZltDriver({
    HttpClientAdapter? httpClientAdapter,
    AsyncMutex? sessionMutex,
    Duration? ussdPollTimeout,
    Duration? ussdPollInterval,
    bool allowLoopbackForTests = false,
  })  : _httpClientAdapter = httpClientAdapter,
        _sessionMutex = sessionMutex ?? AsyncMutex(),
        _ussdPollTimeout = ussdPollTimeout ?? NetworkConstants.ussdPollTimeout,
        _ussdPollInterval =
            ussdPollInterval ?? NetworkConstants.ussdPollInterval,
        _allowLoopbackForTests = allowLoopbackForTests;

  final HttpClientAdapter? _httpClientAdapter;
  final AsyncMutex _sessionMutex;
  final Duration _ussdPollTimeout;
  final Duration _ussdPollInterval;
  final bool _allowLoopbackForTests;

  static const _getEndpoint = '/reqproc/proc_get';
  static const _postEndpoint = '/reqproc/proc_post';

  @override
  MiFiDriverType get driverType => MiFiDriverType.tozedZlt;

  @override
  Future<bool> probe(String gatewayIp) async {
    final client = _newClient();
    try {
      final res = await client.dio.get<String>(
        'http://$gatewayIp$_getEndpoint',
        queryParameters: {
          'isTest': 'false',
          'cmd':
              'battery_pers,battery_vol_percent,battery_charging,signalbar,network_type,wa_inner_version,loginfo',
          'multi_data': '1',
        },
        options: _headers(gatewayIp),
      );
      if (res.statusCode == 200 && res.data != null) {
        final json = _tryDecodeJsonMap(res.data!);
        if (json != null && json.isNotEmpty) {
          return true;
        }
      }

      // Secondary probe: single-cmd check for firmwares that reject multi_data before login
      final singleRes = await client.dio.get<String>(
        'http://$gatewayIp$_getEndpoint',
        queryParameters: {
          'isTest': 'false',
          'cmd': 'loginfo',
        },
        options: _headers(gatewayIp),
      );
      if (singleRes.statusCode == 200 && singleRes.data != null) {
        final singleJson = _tryDecodeJsonMap(singleRes.data!);
        if (singleJson != null && singleJson.isNotEmpty) {
          return true;
        }
      }

      // Tertiary probe: check if root page serves the ZLT #index_status SPA
      final rootRes = await client.dio.get<String>('http://$gatewayIp/');
      final html = (rootRes.data ?? '').toLowerCase();
      if (rootRes.statusCode == 200 &&
          (html.contains('index_status') ||
              html.contains('reqproc/proc_get') ||
              html.contains('tozed') ||
              html.contains('zlt'))) {
        return true;
      }

      return false;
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
      return await _fetchStatusInternal(client.dio, gatewayIp);
    } on MiFiAuthException {
      if (credentials == null || credentials.isEmpty) rethrow;
      return _withAuthenticatedSession(
        gatewayIp,
        credentials,
        (dio, _) => _fetchStatusInternal(dio, gatewayIp),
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
      await _withAuthenticatedSession(
        gatewayIp,
        creds,
        (_, __) async => true,
      );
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
    return _withAuthenticatedSession(gatewayIp, creds, (dio, _) async {
      final res = await dio.get<String>(
        'http://$gatewayIp$_getEndpoint',
        queryParameters: {
          'isTest': 'false',
          'cmd': 'station_list',
          'multi_data': '1',
        },
        options: _headers(gatewayIp),
      );
      final map = _decodeJsonMapOrThrow(res.data, 'ZLT connected clients');
      final rawList = map['station_list'] ?? map['lan_station_list'];
      if (rawList is! List) return const [];

      final clients = <ConnectedClient>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        final mac = (item['mac_addr'] ?? item['mac'] ?? '').toString().trim();
        if (mac.isEmpty) continue;
        final host =
            (item['hostname'] ?? item['host_name'] ?? item['name'] ?? '')
                .toString()
                .trim();
        final ip = (item['ip_addr'] ?? item['ip'] ?? '').toString().trim();
        clients.add(
          ConnectedClient(
            macAddress: mac,
            hostName: host.isEmpty ? null : host,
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
    return _withAuthenticatedSession(gatewayIp, creds, (dio, _) async {
      final res = await dio.get<String>(
        'http://$gatewayIp$_getEndpoint',
        queryParameters: {
          'isTest': 'false',
          'cmd': 'sms_data_total',
          'page': '0',
          'data_per_page': '$count',
          'mem_store': '1',
          'tags': '10',
          'order_by': 'order by id desc',
        },
        options: _headers(gatewayIp),
      );
      final map = _decodeJsonMapOrThrow(res.data, 'ZLT SMS inbox');
      final rawMessages = map['messages'];
      if (rawMessages is! List) return const [];

      final list = <SmsMessage>[];
      for (final entry in rawMessages) {
        if (entry is! Map) continue;
        final id = (entry['id'] ?? '').toString();
        final number = (entry['number'] ?? 'Unknown').toString();
        final rawContent = (entry['content'] ?? '').toString();
        final decodedBody = TelemetryFormatters.decodeUcs2Hex(rawContent);
        final rawDate = (entry['date'] ?? '').toString();
        final tag = (entry['tag'] ?? '0').toString();
        list.add(
          SmsMessage(
            id: id.isEmpty ? '${number}_${rawDate.hashCode}' : id,
            sender: number,
            body: decodedBody,
            receivedAt: ZteDriver.parseZteDate(rawDate),
            isRead: tag != '1',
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
    return _withAuthenticatedSession(gatewayIp, creds, (dio, session) async {
      final form = <String, String>{
        'isTest': 'false',
        'goformId': 'USSD_PROCESS',
        'USSD_operator': 'ussd_send',
        'USSD_send_number': ussdCode,
        'notCallback': 'true',
        if (session.adToken != null) 'AD': session.adToken!,
      };

      final sendRes = await dio.post<String>(
        'http://$gatewayIp$_postEndpoint',
        data: form,
        options: _headers(gatewayIp, isFormPost: true),
      );
      final sendJson = _tryDecodeJsonMap(sendRes.data ?? '');
      if (sendJson != null && sendJson['result'] == 'failure') {
        throw const UssdUnsupportedException(
          detail: 'ZLT USSD_PROCESS returned failure',
        );
      }

      final deadline = DateTime.now().add(_ussdPollTimeout);
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(_ussdPollInterval);
        final pollRes = await dio.get<String>(
          'http://$gatewayIp$_getEndpoint',
          queryParameters: {
            'isTest': 'false',
            'cmd': 'ussd_data_info',
          },
          options: _headers(gatewayIp),
        );
        final pollJson = _tryDecodeJsonMap(pollRes.data ?? '');
        if (pollJson == null) continue;

        final rawData = (pollJson['ussd_data'] ?? '').toString().trim();
        final action = (pollJson['ussd_action'] ?? '').toString().trim();
        if (rawData.isNotEmpty) {
          return TelemetryFormatters.decodeUcs2Hex(rawData);
        }
        if (action == '2') {
          throw const UssdUnsupportedException(
            detail: 'ZLT USSD session ended without reply',
          );
        }
      }
      throw const UssdTimeoutException(
        detail: 'ZLT ussd_data_info timed out after 12 seconds',
      );
    });
  }

  @override
  Future<void> sendSms(
    String gatewayIp,
    MiFiCredentials creds,
    String recipient,
    String body,
  ) {
    return _withAuthenticatedSession(gatewayIp, creds, (dio, session) async {
      final now = DateTime.now();
      final smsTime =
          '${(now.year % 100).toString().padLeft(2, '0')};'
          '${now.month.toString().padLeft(2, '0')};'
          '${now.day.toString().padLeft(2, '0')};'
          '${now.hour.toString().padLeft(2, '0')};'
          '${now.minute.toString().padLeft(2, '0')};'
          '${now.second.toString().padLeft(2, '0')};+1';

      final form = <String, String>{
        'isTest': 'false',
        'goformId': 'SEND_SMS',
        'notCallback': 'true',
        'Number': recipient,
        'sms_time': smsTime,
        'MessageBody': TelemetryFormatters.encodeUcs2Hex(body),
        'ID': '-1',
        'encode_type': 'UNICODE',
        if (session.adToken != null) 'AD': session.adToken!,
      };

      final res = await dio.post<String>(
        'http://$gatewayIp$_postEndpoint',
        data: form,
        options: _headers(gatewayIp, isFormPost: true),
      );
      final map = _tryDecodeJsonMap(res.data ?? '');
      if (map != null && map['result'] == 'failure') {
        throw const MiFiProtocolException('ZLT router failed to send SMS.');
      }
    });
  }

  @override
  Future<void> logout(String gatewayIp) async {
    final client = _newClient();
    try {
      await _logoutInternal(client.dio, gatewayIp, null);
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
        'http://$gatewayIp$_getEndpoint',
        queryParameters: {
          'isTest': 'false',
          'cmd':
              'battery_pers,battery_vol_percent,battery_charging,battery,signalbar,network_type,network_provider,sta_count,wa_inner_version,device_model,loginfo',
          'multi_data': '1',
        },
        options: _headers(gatewayIp),
      );
      buffer.writeln('GET $_getEndpoint -> HTTP ${res.statusCode}');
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
  // Internal Tozed ZLT session & telemetry helpers
  // ---------------------------------------------------------------------------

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
    Future<T> Function(Dio dio, _ZltSessionState session) action,
  ) {
    return _sessionMutex.synchronized(() async {
      final client = _newClient();
      _ZltSessionState? session;
      var loggedIn = false;
      try {
        session = await _login(client.dio, gatewayIp, creds);
        loggedIn = true;
        return await action(client.dio, session);
      } on DioException catch (e) {
        throw _mapDioError(e, gatewayIp);
      } finally {
        if (loggedIn) {
          try {
            await _logoutInternal(client.dio, gatewayIp, session?.adToken);
          } catch (_) {}
        }
        client.dio.close();
      }
    });
  }

  Future<_ZltSessionState> _login(
    Dio dio,
    String gatewayIp,
    MiFiCredentials creds,
  ) async {
    String ld = '';
    String rd = '';
    String randomLogin = '';
    String firmware = '';

    try {
      final metaRes = await dio.get<String>(
        'http://$gatewayIp$_getEndpoint',
        queryParameters: {
          'isTest': 'false',
          'cmd': 'LD,RD,random_login,wa_inner_version,cr_version',
          'multi_data': '1',
        },
        options: _headers(gatewayIp),
      );
      final meta = _tryDecodeJsonMap(metaRes.data ?? '');
      if (meta != null) {
        ld = (meta['LD'] ?? '').toString().trim();
        rd = (meta['RD'] ?? '').toString().trim();
        randomLogin = (meta['random_login'] ?? '').toString().trim();
        firmware =
            '${meta['wa_inner_version'] ?? ''}${meta['cr_version'] ?? ''}'
                .trim();
      }
    } catch (_) {}

    final adToken = (rd.isNotEmpty && firmware.isNotEmpty)
        ? ZteDriver.computeZteAdToken(firmwareVersion: firmware, rdToken: rd)
        : null;

    // Build ordered password encodings supported across Tozed ZLT firmware builds:
    // 1. Challenge nonce SHA-256 + Base64 (when random_login is supplied)
    // 2. LD-salted SHA-256 (when LD is supplied)
    // 3. Base64 password (standard Tozed ZLT M30/M80/S10G default)
    final candidates = <String>[
      if (randomLogin.isNotEmpty)
        encodeZltNoncePassword(password: creds.password, nonce: randomLogin),
      if (ld.isNotEmpty)
        ZteDriver.encodeZtePassword(password: creds.password, ldToken: ld),
      base64Encode(utf8.encode(creds.password)),
    ];

    String lastResult = 'unknown';
    for (final encodedPassword in candidates) {
      final loginRes = await dio.post<String>(
        'http://$gatewayIp$_postEndpoint',
        data: <String, String>{
          'isTest': 'false',
          'goformId': 'LOGIN',
          'username': creds.username,
          'password': encodedPassword,
          if (adToken != null) 'AD': adToken,
        },
        options: _headers(gatewayIp, isFormPost: true),
      );
      final loginMap = _tryDecodeJsonMap(loginRes.data ?? '');
      final result = (loginMap?['result'] ?? '').toString().toLowerCase();
      lastResult = result;
      if (result == '0' || result == 'success') {
        return _ZltSessionState(adToken: adToken);
      }
    }

    throw MiFiAuthException(
      message: 'Invalid ZLT router username or password.',
      detail: 'ZLT LOGIN result: $lastResult',
    );
  }

  Future<void> _logoutInternal(
    Dio dio,
    String gatewayIp,
    String? adToken,
  ) async {
    await dio.post<String>(
      'http://$gatewayIp$_postEndpoint',
      data: <String, String>{
        'isTest': 'false',
        'goformId': 'LOGOUT',
        if (adToken != null) 'AD': adToken,
      },
      options: _headers(gatewayIp, isFormPost: true),
    );
  }

  Future<MiFiStatus> _fetchStatusInternal(Dio dio, String gatewayIp) async {
    final res = await dio.get<String>(
      'http://$gatewayIp$_getEndpoint',
      queryParameters: {
        'isTest': 'false',
        'cmd':
            'battery_pers,battery_vol_percent,battery_charging,battery,battery_status,signalbar,network_type,network_provider,network_provider_fullname,realtime_rx_bytes,realtime_tx_bytes,total_rx_bytes,total_tx_bytes,sta_count,wifi_sta_count,lte_rsrp,realtime_time,wa_inner_version,device_model,loginfo',
        'multi_data': '1',
      },
      options: _headers(gatewayIp),
    );

    final json = _decodeJsonMapOrThrow(res.data, 'ZLT status');

    final hasTelemetry = json.containsKey('battery_pers') ||
        json.containsKey('battery_vol_percent') ||
        json.containsKey('battery') ||
        json.containsKey('signalbar') ||
        json.containsKey('network_type');

    if (!hasTelemetry &&
        (json['loginfo'] == 'nok' || json['result'] == 'failure')) {
      throw const MiFiAuthException(
        message: 'ZLT router requires admin login to read telemetry.',
        requiresCredentials: true,
      );
    }

    final rawBattery = _firstNonEmpty(json, const [
      'battery_vol_percent',
      'battery_pers',
      'battery',
    ]);
    final batteryPercent = _parseBatteryPercent(rawBattery);

    final chargingRaw = _firstNonEmpty(json, const [
      'battery_charging',
      'battery_status',
    ]);
    final chargingState = _parseCharging(chargingRaw, batteryPercent);

    final bars = int.tryParse((json['signalbar'] ?? '0').toString()) ?? 0;
    final netTypeRaw = (json['network_type'] ?? '').toString();
    final provider = _firstNonEmpty(json, const [
      'network_provider_fullname',
      'network_provider',
    ]);
    final rsrp = int.tryParse((json['lte_rsrp'] ?? '').toString());
    final staCount = int.tryParse(
          _firstNonEmpty(json, const ['sta_count', 'wifi_sta_count']),
        ) ??
        0;
    final rx = int.tryParse((json['realtime_rx_bytes'] ?? '0').toString()) ?? 0;
    final tx = int.tryParse((json['realtime_tx_bytes'] ?? '0').toString()) ?? 0;
    final totalRx =
        int.tryParse((json['total_rx_bytes'] ?? '0').toString()) ?? 0;
    final totalTx =
        int.tryParse((json['total_tx_bytes'] ?? '0').toString()) ?? 0;
    final duration =
        int.tryParse((json['realtime_time'] ?? '0').toString()) ?? 0;
    final model = _firstNonEmpty(json, const [
      'device_model',
      'wa_inner_version',
    ]);

    return MiFiStatus(
      battery: BatteryInfo(
        percentage: batteryPercent.clamp(0, 100),
        chargingState: chargingState,
      ),
      signal: SignalInfo(
        bars: bars.clamp(0, 5),
        networkGeneration: _parseNetworkType(netTypeRaw),
        rsrpDbm: rsrp,
        operatorName: provider.isEmpty ? null : provider,
        detectedCarrier: CarrierType.detectFromOperator(operatorName: provider),
      ),
      connectedClientsCount: staCount,
      sessionDownloadBytes: rx,
      sessionUploadBytes: tx,
      totalDownloadBytes: totalRx,
      totalUploadBytes: totalTx,
      connectionDurationSeconds: duration,
      gatewayIp: gatewayIp,
      deviceModel: model.isEmpty ? 'ZLT MiFi' : model,
      fetchedAt: DateTime.now(),
    );
  }

  /// Computes `base64(sha256(nonce + password))` used by newer Tozed ZLT builds.
  static String encodeZltNoncePassword({
    required String password,
    required String nonce,
  }) {
    final digest = sha256.convert(utf8.encode('$nonce$password')).toString();
    return base64Encode(utf8.encode(digest));
  }

  static String _firstNonEmpty(Map<String, dynamic> map, List<String> keys) {
    for (final k in keys) {
      final v = map[k]?.toString().trim() ?? '';
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  static int _parseBatteryPercent(String raw) {
    final parsed = int.tryParse(raw.replaceAll('%', '').trim());
    if (parsed == null) return 0;
    if (parsed >= 0 && parsed <= 4) return parsed * 25;
    return parsed.clamp(0, 100);
  }

  static BatteryChargingState _parseCharging(String raw, int percent) {
    switch (raw.trim().toLowerCase()) {
      case '1':
      case 'charging':
        return percent >= 100
            ? BatteryChargingState.full
            : BatteryChargingState.charging;
      case '2':
      case 'full':
        return BatteryChargingState.full;
      case '0':
      case 'discharging':
        return BatteryChargingState.discharging;
      default:
        return BatteryChargingState.unknown;
    }
  }

  static NetworkGeneration _parseNetworkType(String raw) {
    final upper = raw.trim().toUpperCase();
    if (upper.isEmpty || upper == 'NO_SERVICE' || upper == 'LIMITED_SERVICE') {
      return NetworkGeneration.noService;
    }
    if (upper.contains('5G') || upper.contains('NR') || upper.contains('ENDC')) {
      return NetworkGeneration.fiveG;
    }
    if (upper.contains('LTE_CA') || upper.contains('4G+')) {
      return NetworkGeneration.fourGPlus;
    }
    if (upper.contains('LTE') || upper.contains('4G')) {
      return NetworkGeneration.fourG;
    }
    if (upper.contains('WCDMA') ||
        upper.contains('HSPA') ||
        upper.contains('UMTS') ||
        upper.contains('3G')) {
      return NetworkGeneration.threeG;
    }
    if (upper.contains('GSM') ||
        upper.contains('EDGE') ||
        upper.contains('GPRS') ||
        upper.contains('2G')) {
      return NetworkGeneration.twoG;
    }
    return NetworkGeneration.unknown;
  }

  static Options _headers(String gatewayIp, {bool isFormPost = false}) {
    return Options(
      headers: {
        'Referer': 'http://$gatewayIp/index.html',
        'Origin': 'http://$gatewayIp',
        'X-Requested-With': 'XMLHttpRequest',
        if (isFormPost)
          'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
      },
      contentType: isFormPost ? Headers.formUrlEncodedContentType : null,
    );
  }

  static Map<String, dynamic>? _tryDecodeJsonMap(String raw) {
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

  static Map<String, dynamic> _decodeJsonMapOrThrow(
    String? raw,
    String context,
  ) {
    final map = _tryDecodeJsonMap(raw ?? '');
    if (map == null) {
      throw MiFiProtocolException(
        'Unexpected JSON payload from ZLT router while loading $context.',
      );
    }
    return map;
  }

  static MiFiException _mapDioError(DioException e, String gatewayIp) {
    if (e.error is MiFiException) return e.error as MiFiException;
    return GatewayUnreachableException(
      gatewayIp: gatewayIp,
      detail: e.type.name,
    );
  }
}

class _ZltSessionState {
  const _ZltSessionState({this.adToken});
  final String? adToken;
}
