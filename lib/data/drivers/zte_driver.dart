import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../core/constants/carrier_constants.dart';
import '../../core/constants/network_constants.dart';
import '../../core/errors/mifi_exceptions.dart';
import '../../core/utils/async_mutex.dart';
import '../../core/utils/debug_logger.dart';
import '../../core/utils/formatters.dart';
import '../../domain/entities/battery_info.dart';
import '../../domain/entities/connected_client.dart';
import '../../domain/entities/mifi_credentials.dart';
import '../../domain/entities/mifi_profile.dart';
import '../../domain/entities/mifi_status.dart';
import '../../domain/entities/signal_info.dart';
import '../../domain/entities/sms_message.dart';
import 'mifi_driver.dart';

/// Hardware driver for ZTE Mobile WiFi routers (MF920, MF971, MU5001, etc. — Section 5.3).
///
/// Communicates with `/goform/goform_get_cmd_process` and `/goform/goform_set_cmd_process`
/// with required `Referer: http://{ip}/index.html`, supports both legacy Base64 and
/// newer SHA-256 salted (`LD`/`RD`) authentication, decodes UCS-2 hex SMS/USSD bodies,
/// and enforces ephemeral single-session login -> execute -> logout via [AsyncMutex].
class ZteDriver implements MiFiDriver {
  ZteDriver({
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

  @override
  MiFiDriverType get driverType => MiFiDriverType.zte;

  @override
  Future<bool> probe(String gatewayIp) async {
    final client = _newClient();
    try {
      final res = await client.dio.get<String>(
        'http://$gatewayIp/goform/goform_get_cmd_process',
        queryParameters: {
          'isTest': 'false',
          'cmd': 'battery_pers,battery_charging,network_type',
          'multi_data': '1',
        },
        options: _zteHeaders(gatewayIp),
      );
      MyFiLog.d(
        'ZTE',
        'probe /goform HTTP ${res.statusCode} body=${(res.data ?? '').length > 180 ? res.data!.substring(0, 180) : (res.data ?? '')}',
      );
      if (res.statusCode != 200 || res.data == null) return false;
      final json = _tryDecodeJsonMap(res.data!);
      if (json == null) return false;
      return json.containsKey('battery_pers') ||
          json.containsKey('battery_charging') ||
          json.containsKey('network_type');
    } catch (e) {
      MyFiLog.d('ZTE', 'probe exception: $e');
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
      return await _fetchStatusMap(client.dio, gatewayIp);
    } on MiFiAuthException {
      if (credentials == null || credentials.isEmpty) rethrow;
      return _withAuthenticatedSession(
        gatewayIp,
        credentials,
        (dio, _) => _fetchStatusMap(dio, gatewayIp),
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
        'http://$gatewayIp/goform/goform_get_cmd_process',
        queryParameters: {
          'isTest': 'false',
          'cmd': 'station_list',
          'multi_data': '1',
        },
        options: _zteHeaders(gatewayIp),
      );
      final map = _decodeJsonMapOrThrow(res.data, 'ZTE connected clients');
      final rawList = map['station_list'];
      if (rawList is! List) return const [];

      final clients = <ConnectedClient>[];
      for (final item in rawList) {
        if (item is! Map) continue;
        final mac = (item['mac_addr'] ?? item['mac'] ?? '').toString().trim();
        if (mac.isEmpty) continue;
        final host = (item['hostname'] ?? item['host_name'] ?? '').toString().trim();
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
        'http://$gatewayIp/goform/goform_get_cmd_process',
        queryParameters: {
          'isTest': 'false',
          'cmd': 'sms_data_total',
          'page': '0',
          'data_per_page': '$count',
          'mem_store': '1',
          'tags': '10',
          'order_by': 'order by id desc',
        },
        options: _zteHeaders(gatewayIp),
      );
      final map = _decodeJsonMapOrThrow(res.data, 'ZTE SMS inbox');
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
            receivedAt: parseZteDate(rawDate),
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
      final sendForm = <String, String>{
        'isTest': 'false',
        'goformId': 'USSD_PROCESS',
        'USSD_operator': 'ussd_send',
        'USSD_send_number': ussdCode,
        'notCallback': 'true',
        if (session.adToken != null) 'AD': session.adToken!,
      };

      final sendRes = await dio.post<String>(
        'http://$gatewayIp/goform/goform_set_cmd_process',
        data: sendForm,
        options: _zteHeaders(gatewayIp, isFormPost: true),
      );
      final sendJson = _tryDecodeJsonMap(sendRes.data ?? '');
      if (sendJson != null && sendJson['result'] == 'failure') {
        throw const UssdUnsupportedException(
          detail: 'ZTE USSD_PROCESS returned failure',
        );
      }

      final deadline = DateTime.now().add(_ussdPollTimeout);
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(_ussdPollInterval);
        final pollRes = await dio.get<String>(
          'http://$gatewayIp/goform/goform_get_cmd_process',
          queryParameters: {
            'isTest': 'false',
            'cmd': 'ussd_data_info',
          },
          options: _zteHeaders(gatewayIp),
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
            detail: 'ZTE USSD session terminated with empty reply',
          );
        }
      }
      throw const UssdTimeoutException(
        detail: 'ZTE ussd_data_info timed out after 12 seconds',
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
        'http://$gatewayIp/goform/goform_set_cmd_process',
        data: form,
        options: _zteHeaders(gatewayIp, isFormPost: true),
      );
      final map = _tryDecodeJsonMap(res.data ?? '');
      if (map != null && map['result'] == 'failure') {
        throw const MiFiProtocolException('ZTE router failed to send SMS.');
      }
    });
  }

  @override
  Future<void> logout(String gatewayIp) async {
    final client = _newClient();
    try {
      await _logoutInternal(client.dio, gatewayIp, null);
    } catch (_) {
      // Best-effort logout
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
        'http://$gatewayIp/goform/goform_get_cmd_process',
        queryParameters: {
          'isTest': 'false',
          'cmd':
              'battery_pers,battery_charging,signalbar,network_type,network_provider,sta_count,wa_inner_version',
          'multi_data': '1',
        },
        options: _zteHeaders(gatewayIp),
      );
      buffer.writeln(
        'GET /goform/goform_get_cmd_process -> HTTP ${res.statusCode}',
      );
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
  // Internal ZTE auth & parsing helpers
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
    Future<T> Function(Dio dio, _ZteSessionState session) action,
  ) {
    return _sessionMutex.synchronized(() async {
      final client = _newClient();
      _ZteSessionState? session;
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

  Future<_ZteSessionState> _login(
    Dio dio,
    String gatewayIp,
    MiFiCredentials creds,
  ) async {
    // Query LD/RD salts & firmware version to determine SHA-256 salted vs legacy Base64 login
    String ld = '';
    String rd = '';
    String firmware = '';
    try {
      final metaRes = await dio.get<String>(
        'http://$gatewayIp/goform/goform_get_cmd_process',
        queryParameters: {
          'isTest': 'false',
          'cmd': 'LD,RD,wa_inner_version,cr_version',
          'multi_data': '1',
        },
        options: _zteHeaders(gatewayIp),
      );
      final meta = _tryDecodeJsonMap(metaRes.data ?? '');
      if (meta != null) {
        ld = (meta['LD'] ?? '').toString().trim();
        rd = (meta['RD'] ?? '').toString().trim();
        firmware =
            '${meta['wa_inner_version'] ?? ''}${meta['cr_version'] ?? ''}'.trim();
      }
    } catch (_) {}

    final encodedPassword = encodeZtePassword(
      password: creds.password,
      ldToken: ld,
    );

    final adToken = (rd.isNotEmpty && firmware.isNotEmpty)
        ? computeZteAdToken(firmwareVersion: firmware, rdToken: rd)
        : null;

    final loginRes = await dio.post<String>(
      'http://$gatewayIp/goform/goform_set_cmd_process',
      data: <String, String>{
        'isTest': 'false',
        'goformId': 'LOGIN',
        'password': encodedPassword,
        if (adToken != null) 'AD': adToken,
      },
      options: _zteHeaders(gatewayIp, isFormPost: true),
    );

    final loginMap = _decodeJsonMapOrThrow(loginRes.data, 'ZTE login');
    final result = (loginMap['result'] ?? '').toString();
    // ZTE returns "0" on login success; "3" = wrong password; "1"/"failure" = error
    if (result != '0' && result != 'success') {
      throw MiFiAuthException(
        message: 'Invalid ZTE admin password.',
        detail: 'ZTE LOGIN result: $result',
      );
    }

    // Refresh RD after login for subsequent mutating POSTs if supported
    String? postLoginAd = adToken;
    if (firmware.isNotEmpty) {
      try {
        final rdRes = await dio.get<String>(
          'http://$gatewayIp/goform/goform_get_cmd_process',
          queryParameters: {'isTest': 'false', 'cmd': 'RD'},
          options: _zteHeaders(gatewayIp),
        );
        final rdMap = _tryDecodeJsonMap(rdRes.data ?? '');
        final freshRd = (rdMap?['RD'] ?? '').toString().trim();
        if (freshRd.isNotEmpty) {
          postLoginAd = computeZteAdToken(
            firmwareVersion: firmware,
            rdToken: freshRd,
          );
        }
      } catch (_) {}
    }

    return _ZteSessionState(adToken: postLoginAd);
  }

  Future<void> _logoutInternal(
    Dio dio,
    String gatewayIp,
    String? adToken,
  ) async {
    await dio.post<String>(
      'http://$gatewayIp/goform/goform_set_cmd_process',
      data: <String, String>{
        'isTest': 'false',
        'goformId': 'LOGOUT',
        if (adToken != null) 'AD': adToken,
      },
      options: _zteHeaders(gatewayIp, isFormPost: true),
    );
  }

  Future<MiFiStatus> _fetchStatusMap(Dio dio, String gatewayIp) async {
    final res = await dio.get<String>(
      'http://$gatewayIp/goform/goform_get_cmd_process',
      queryParameters: {
        'isTest': 'false',
        'cmd':
            'battery_pers,battery_charging,battery_vol_percent,signalbar,network_type,network_provider,realtime_rx_bytes,realtime_tx_bytes,total_rx_bytes,total_tx_bytes,sta_count,lte_rsrp,realtime_time,wa_inner_version',
        'multi_data': '1',
      },
      options: _zteHeaders(gatewayIp),
    );

    final json = _decodeJsonMapOrThrow(res.data, 'ZTE status');
    if (json['loginfo'] == 'nok' && !json.containsKey('battery_pers')) {
      throw const MiFiAuthException(
        message: 'ZTE router requires login to read telemetry.',
        requiresCredentials: true,
      );
    }

    final rawBattery = (json['battery_pers'] ?? json['battery_vol_percent'] ?? '0')
        .toString();
    final batteryPercent = _parseZteBatteryPercent(rawBattery);
    final chargingRaw = (json['battery_charging'] ?? '').toString().trim();
    final chargingState = _parseZteCharging(chargingRaw, batteryPercent);

    final bars = int.tryParse((json['signalbar'] ?? '0').toString()) ?? 0;
    final netTypeRaw = (json['network_type'] ?? '').toString();
    final provider = (json['network_provider'] ?? '').toString().trim();
    final rsrp = int.tryParse((json['lte_rsrp'] ?? '').toString());
    final staCount = int.tryParse((json['sta_count'] ?? '0').toString()) ?? 0;
    final rx = int.tryParse((json['realtime_rx_bytes'] ?? '0').toString()) ?? 0;
    final tx = int.tryParse((json['realtime_tx_bytes'] ?? '0').toString()) ?? 0;
    final totalRx = int.tryParse((json['total_rx_bytes'] ?? '0').toString()) ?? 0;
    final totalTx = int.tryParse((json['total_tx_bytes'] ?? '0').toString()) ?? 0;
    final duration = int.tryParse((json['realtime_time'] ?? '0').toString()) ?? 0;
    final fw = (json['wa_inner_version'] ?? '').toString().trim();

    return MiFiStatus(
      battery: BatteryInfo(
        percentage: batteryPercent.clamp(0, 100),
        chargingState: chargingState,
      ),
      signal: SignalInfo(
        bars: bars.clamp(0, 5),
        networkGeneration: _parseZteNetworkType(netTypeRaw),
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
      deviceModel: fw.isEmpty ? 'ZTE MiFi' : fw,
      fetchedAt: DateTime.now(),
    );
  }

  /// Pure ZTE password encoder supporting both newer SHA-256 `LD` salt and legacy Base64.
  static String encodeZtePassword({
    required String password,
    required String ldToken,
  }) {
    if (ldToken.isNotEmpty) {
      final passShaUpper =
          sha256.convert(utf8.encode(password)).toString().toUpperCase();
      return sha256
          .convert(utf8.encode('$passShaUpper$ldToken'))
          .toString()
          .toUpperCase();
    }
    return base64Encode(utf8.encode(password));
  }

  /// Computes ZTE's `AD` request anti-CSRF token for newer firmwares.
  static String computeZteAdToken({
    required String firmwareVersion,
    required String rdToken,
  }) {
    final fwMd5 = md5.convert(utf8.encode(firmwareVersion)).toString();
    return md5.convert(utf8.encode('$fwMd5$rdToken')).toString();
  }

  static int _parseZteBatteryPercent(String raw) {
    final parsed = int.tryParse(raw.replaceAll('%', '').trim());
    if (parsed == null) return 0;
    // Some older ZTE firmwares return 0..4 battery level steps instead of 0..100
    if (parsed >= 0 && parsed <= 4) {
      return parsed * 25;
    }
    return parsed.clamp(0, 100);
  }

  static BatteryChargingState _parseZteCharging(String raw, int percent) {
    switch (raw) {
      case '1':
        return percent >= 100
            ? BatteryChargingState.full
            : BatteryChargingState.charging;
      case '2':
        return BatteryChargingState.full;
      case '0':
        return BatteryChargingState.discharging;
      default:
        return BatteryChargingState.unknown;
    }
  }

  static NetworkGeneration _parseZteNetworkType(String raw) {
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

  /// Parses ZTE SMS date formats such as `"26,12,07,14,30,05,+4"` or ISO dates.
  static DateTime parseZteDate(String raw) {
    final cleaned = raw.trim();
    final parts = cleaned.split(',');
    if (parts.length >= 6) {
      final yy = int.tryParse(parts[0]);
      final mm = int.tryParse(parts[1]);
      final dd = int.tryParse(parts[2]);
      final hh = int.tryParse(parts[3]);
      final min = int.tryParse(parts[4]);
      final sec = int.tryParse(parts[5]);
      if (yy != null &&
          mm != null &&
          dd != null &&
          hh != null &&
          min != null &&
          sec != null) {
        final fullYear = yy < 100 ? 2000 + yy : yy;
        return DateTime(fullYear, mm, dd, hh, min, sec);
      }
    }
    return DateTime.tryParse(cleaned.replaceFirst(' ', 'T')) ?? DateTime.now();
  }

  static Options _zteHeaders(String gatewayIp, {bool isFormPost = false}) {
    return Options(
      headers: {
        'Referer': 'http://$gatewayIp/index.html',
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
        'Unexpected JSON payload from ZTE router while loading $context.',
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

class _ZteSessionState {
  const _ZteSessionState({this.adToken});
  final String? adToken;
}
