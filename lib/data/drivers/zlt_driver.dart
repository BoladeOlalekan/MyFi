import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../core/constants/carrier_constants.dart';
import '../../core/constants/network_constants.dart';
import '../../core/errors/mifi_exceptions.dart';
import '../../core/network/router_wakeup_interceptor.dart';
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
import 'zte_driver.dart';

/// Protocol dialect spoken by a Tozed Kangwei / ZLT gateway.
enum _ZltProtocolMode {
  /// Modern `mini_httpd` JSON CGI (`POST /cgi-bin/http.cgi`), used by
  /// MTN Broadband 4G MiFi ZLT M80 PLUS and newer ZLT firmwares.
  cgiJson,

  /// Legacy ZTE-derived `/reqproc/proc_get` & `/reqproc/proc_post` API
  /// used by older ZLT M30 / M30S / S10G builds.
  reqproc,
}

/// Hardware driver for Tozed Kangwei / ZLT 4G MiFi & CPE routers
/// (e.g., MTN Broadband 4G MiFi ZLT M80 PLUS, ZLT M30 / M30S / M60 / S10G / S20).
///
/// Supports both:
/// 1. Modern Tozed `mini_httpd` JSON CGI (`POST /cgi-bin/http.cgi` with
///    `cmd: 1/3/23/25/26/29/53/58/99/100/101`, SHA-256 token+password auth,
///    and automatic wake-up retry when idle `mini_httpd` replies 302 / resets).
/// 2. Legacy `/reqproc/proc_get` & `/reqproc/proc_post` firmware builds.
///
/// Enforces ephemeral login -> action -> logout serialization via [AsyncMutex].
class ZltDriver implements MiFiDriver {
  ZltDriver({
    HttpClientAdapter? httpClientAdapter,
    AsyncMutex? sessionMutex,
    Duration? ussdPollTimeout,
    Duration? ussdPollInterval,
    Duration? wakeUpRetryDelay,
    bool allowLoopbackForTests = false,
  })  : _httpClientAdapter = httpClientAdapter,
        _sessionMutex = sessionMutex ?? AsyncMutex(),
        _ussdPollTimeout = ussdPollTimeout ?? NetworkConstants.ussdPollTimeout,
        _ussdPollInterval =
            ussdPollInterval ?? NetworkConstants.ussdPollInterval,
        _wakeUpRetryDelay =
            wakeUpRetryDelay ?? NetworkConstants.routerWakeUpDelay,
        _allowLoopbackForTests = allowLoopbackForTests;

  final HttpClientAdapter? _httpClientAdapter;
  final AsyncMutex _sessionMutex;
  final Duration _ussdPollTimeout;
  final Duration _ussdPollInterval;
  final Duration _wakeUpRetryDelay;
  final bool _allowLoopbackForTests;

  static const _cgiEndpoint = '/cgi-bin/http.cgi';
  static const _getEndpoint = '/reqproc/proc_get';
  static const _postEndpoint = '/reqproc/proc_post';

  /// Tracks whether a gateway responds on `http` or `https`.
  final Map<String, String> _schemeByGateway = {};

  /// Caches detected protocol dialect per gateway IP.
  final Map<String, _ZltProtocolMode> _modeByGateway = {};

  /// Caches router title from CGI `cmd: "1"` (e.g. "MTN Broadband 4G MiFi ZLT M80 PLUS").
  final Map<String, String> _browserTitleByGateway = {};

  String _baseUrl(String gatewayIp, {String? scheme}) =>
      '${scheme ?? _schemeByGateway[gatewayIp] ?? 'http'}://$gatewayIp';

  @override
  MiFiDriverType get driverType => MiFiDriverType.tozedZlt;

  @override
  Future<bool> probe(String gatewayIp) async {
    for (final scheme in const ['http', 'https']) {
      final result = await _probeWithScheme(gatewayIp, scheme);
      if (result.matched) {
        _schemeByGateway[gatewayIp] = scheme;
        return true;
      }
      // If HTTP already got a valid HTTP response (e.g., 404 from another vendor),
      // skip HTTPS to avoid wasting time on closed port 443.
      if (scheme == 'http' && result.receivedHttpResponse) {
        return false;
      }
    }
    return false;
  }

  Future<({bool matched, bool receivedHttpResponse})> _probeWithScheme(
    String gatewayIp,
    String scheme,
  ) async {
    final client = _newClient();
    final base = '$scheme://$gatewayIp';
    var receivedHttp = false;
    try {
      // 1. Primary probe: modern Tozed ZLT JSON CGI (`POST /cgi-bin/http.cgi` cmd=1)
      final cgiRes = await _cgiPostRaw(
        client.dio,
        gatewayIp,
        const {'cmd': '1', 'method': 'GET', 'sessionId': ''},
        scheme: scheme,
        maxWakeRetries: 1,
      );
      if (cgiRes != null) {
        receivedHttp = true;
        final code = cgiRes.statusCode ?? 0;
        if (code == 200 && cgiRes.data != null) {
          final json = _tryDecodeJsonMap(cgiRes.data!);
          if (json != null && _isCgiInitPayload(json)) {
            _modeByGateway[gatewayIp] = _ZltProtocolMode.cgiJson;
            final title = (json['tz_browser_title'] ?? '').toString().trim();
            if (title.isNotEmpty) {
              _browserTitleByGateway[gatewayIp] = title;
            }
            MyFiLog.d(
              'ZLT',
              'probe ($scheme) CGI cmd=1 MATCHED: title="$title"',
            );
            return (matched: true, receivedHttpResponse: true);
          }
        }
      }

      // 2. Secondary probe: legacy `/reqproc/proc_get` multi_data
      final res = await client.dio.get<String>(
        '$base$_getEndpoint',
        queryParameters: {
          'isTest': 'false',
          'cmd':
              'battery_pers,battery_vol_percent,battery_charging,signalbar,network_type,wa_inner_version,loginfo',
          'multi_data': '1',
        },
        options: _headers(gatewayIp, scheme: scheme),
      );
      receivedHttp = true;
      if (res.statusCode == 200 && res.data != null) {
        final json = _tryDecodeJsonMap(res.data!);
        if (json != null && json.isNotEmpty) {
          _modeByGateway[gatewayIp] = _ZltProtocolMode.reqproc;
          return (matched: true, receivedHttpResponse: true);
        }
      }

      // 3. Single-cmd legacy `/reqproc/proc_get` check for gated firmwares
      final singleRes = await client.dio.get<String>(
        '$base$_getEndpoint',
        queryParameters: {
          'isTest': 'false',
          'cmd': 'loginfo',
        },
        options: _headers(gatewayIp, scheme: scheme),
      );
      if (singleRes.statusCode == 200 && singleRes.data != null) {
        final singleJson = _tryDecodeJsonMap(singleRes.data!);
        if (singleJson != null && singleJson.isNotEmpty) {
          _modeByGateway[gatewayIp] = _ZltProtocolMode.reqproc;
          return (matched: true, receivedHttpResponse: true);
        }
      }

      // 4. Tertiary probe: root page serves ZLT `#index_status` SPA
      final rootRes = await client.dio.get<String>(
        '$base/',
        options: Options(followRedirects: false),
      );
      final html = (rootRes.data ?? '').toLowerCase();
      if (rootRes.statusCode == 200 &&
          (html.contains('index_status') ||
              html.contains('reqproc/proc_get') ||
              html.contains('tozed') ||
              html.contains('zlt'))) {
        _modeByGateway[gatewayIp] = _ZltProtocolMode.reqproc;
        return (matched: true, receivedHttpResponse: true);
      }

      return (matched: false, receivedHttpResponse: receivedHttp);
    } catch (e) {
      MyFiLog.d('ZLT', 'probe ($scheme) exception: $e');
      return (matched: false, receivedHttpResponse: receivedHttp);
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
      final mode = await _resolveMode(client.dio, gatewayIp);
      if (mode == _ZltProtocolMode.cgiJson) {
        return await _fetchStatusCgi(client.dio, gatewayIp);
      }
      return await _fetchStatusReqproc(client.dio, gatewayIp);
    } on MiFiAuthException {
      if (credentials == null || credentials.isEmpty) rethrow;
      return _withAuthenticatedSession(
        gatewayIp,
        credentials,
        (dio, session) => session.mode == _ZltProtocolMode.cgiJson
            ? _fetchStatusCgi(dio, gatewayIp, sessionId: session.sessionId ?? '')
            : _fetchStatusReqproc(dio, gatewayIp),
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
    return _withAuthenticatedSession(gatewayIp, creds, (dio, session) async {
      if (session.mode == _ZltProtocolMode.cgiJson) {
        return _fetchConnectedClientsCgi(
          dio,
          gatewayIp,
          session.sessionId ?? '',
        );
      }
      return _fetchConnectedClientsReqproc(dio, gatewayIp);
    });
  }

  @override
  Future<List<SmsMessage>> fetchRecentSms(
    String gatewayIp,
    MiFiCredentials creds, {
    int count = 20,
  }) {
    return _withAuthenticatedSession(gatewayIp, creds, (dio, session) async {
      if (session.mode == _ZltProtocolMode.cgiJson) {
        return _fetchRecentSmsCgi(
          dio,
          gatewayIp,
          session.sessionId ?? '',
          count: count,
        );
      }
      return _fetchRecentSmsReqproc(dio, gatewayIp, count: count);
    });
  }

  @override
  Future<String> sendUssd(
    String gatewayIp,
    MiFiCredentials creds,
    String ussdCode,
  ) {
    return _withAuthenticatedSession(gatewayIp, creds, (dio, session) async {
      if (session.mode == _ZltProtocolMode.cgiJson) {
        return _sendUssdCgi(
          dio,
          gatewayIp,
          session.sessionId ?? '',
          ussdCode,
        );
      }
      return _sendUssdReqproc(dio, gatewayIp, session, ussdCode);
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
      if (session.mode == _ZltProtocolMode.cgiJson) {
        await _sendSmsCgi(
          dio,
          gatewayIp,
          session.sessionId ?? '',
          recipient,
          body,
        );
        return;
      }
      await _sendSmsReqproc(dio, gatewayIp, session, recipient, body);
    });
  }

  @override
  Future<void> logout(String gatewayIp) async {
    final client = _newClient();
    try {
      final mode = _modeByGateway[gatewayIp] ?? _ZltProtocolMode.reqproc;
      if (mode == _ZltProtocolMode.cgiJson) {
        await _logoutCgi(client.dio, gatewayIp, '');
      } else {
        await _logoutReqproc(client.dio, gatewayIp, null);
      }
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
      final cgiInit = await _cgiPostRaw(
        client.dio,
        gatewayIp,
        const {'cmd': '1', 'method': 'GET', 'sessionId': ''},
        maxWakeRetries: 2,
      );
      if (cgiInit != null && cgiInit.statusCode == 200) {
        buffer.writeln('POST $_cgiEndpoint (cmd=1) -> HTTP 200');
        buffer.writeln(_redactZltSensitive(cgiInit.data ?? ''));

        final cgiStatus = await _cgiPostRaw(
          client.dio,
          gatewayIp,
          const {'cmd': '3', 'method': 'GET', 'sessionId': ''},
          maxWakeRetries: 1,
        );
        if (cgiStatus != null) {
          buffer.writeln(
            'POST $_cgiEndpoint (cmd=3) -> HTTP ${cgiStatus.statusCode}',
          );
          buffer.writeln(_redactZltSensitive(cgiStatus.data ?? ''));
        }
        return TelemetryFormatters.redactSensitiveText(buffer.toString());
      }

      final res = await client.dio.get<String>(
        '${_baseUrl(gatewayIp)}$_getEndpoint',
        queryParameters: {
          'isTest': 'false',
          'cmd':
              'battery_pers,battery_vol_percent,battery_charging,battery,signalbar,network_type,network_provider,sta_count,wa_inner_version,device_model,loginfo',
          'multi_data': '1',
        },
        options: _headers(gatewayIp),
      );
      buffer.writeln('GET $_getEndpoint -> HTTP ${res.statusCode}');
      buffer.writeln(_redactZltSensitive(res.data ?? ''));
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
  // Mode A: Modern Tozed ZLT `/cgi-bin/http.cgi` JSON CGI (ZLT M80 PLUS, etc.)
  // ---------------------------------------------------------------------------

  Future<Response<String>?> _cgiPostRaw(
    Dio dio,
    String gatewayIp,
    Map<String, dynamic> payload, {
    String? scheme,
    int maxWakeRetries = 2,
  }) async {
    final base = _baseUrl(gatewayIp, scheme: scheme);
    final body = jsonEncode({
      'sessionId': '',
      ...payload,
    });

    for (var attempt = 0; attempt <= maxWakeRetries; attempt++) {
      try {
        final res = await dio.post<String>(
          '$base$_cgiEndpoint',
          data: body,
          options: Options(
            followRedirects: false,
            validateStatus: (status) => status != null && status < 500,
            extra: const {RouterWakeUpInterceptor.skipKey: true},
            headers: {
              'Referer': '$base/',
              'Origin': base,
              'X-Requested-With': 'XMLHttpRequest',
              'Content-Type': 'application/x-www-form-urlencoded;charset=utf-8',
            },
          ),
        );
        final code = res.statusCode ?? 0;
        // Sleeping mini_httpd wake-up stub responds with HTTP 302 and restarts port 80.
        if (code >= 300 && code < 400 && attempt < maxWakeRetries) {
          MyFiLog.d(
            'ZLT',
            'CGI cmd=${payload['cmd']} got HTTP $code (wake-up); retrying after ${_wakeUpRetryDelay.inMilliseconds}ms',
          );
          if (_wakeUpRetryDelay > Duration.zero) {
            await Future<void>.delayed(_wakeUpRetryDelay);
          }
          continue;
        }
        return res;
      } on DioException catch (e) {
        final isWakeableRefusal = e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.unknown ||
            (e.message?.toLowerCase().contains('connection refused') ?? false);
        if (isWakeableRefusal && attempt < maxWakeRetries) {
          MyFiLog.d(
            'ZLT',
            'CGI cmd=${payload['cmd']} connection refused (attempt ${attempt + 1}); waiting ${_wakeUpRetryDelay.inMilliseconds}ms',
          );
          if (_wakeUpRetryDelay > Duration.zero) {
            await Future<void>.delayed(_wakeUpRetryDelay);
          }
          continue;
        }
        rethrow;
      }
    }
    return null;
  }

  Future<Map<String, dynamic>> _cgiCall(
    Dio dio,
    String gatewayIp,
    Map<String, dynamic> payload, {
    required String context,
  }) async {
    final res = await _cgiPostRaw(dio, gatewayIp, payload);
    if (res == null || res.statusCode != 200) {
      throw MiFiProtocolException(
        'ZLT router returned HTTP ${res?.statusCode ?? 0} while loading $context.',
      );
    }
    final map = _decodeJsonMapOrThrow(res.data, context);
    final msg = (map['message'] ?? '').toString().toUpperCase();
    if (msg == 'NO_AUTH' || msg == 'TIME_OUT') {
      throw const MiFiAuthException(
        message: 'ZLT router session expired or requires login.',
        requiresCredentials: true,
      );
    }
    return map;
  }

  Future<MiFiStatus> _fetchStatusCgi(
    Dio dio,
    String gatewayIp, {
    String sessionId = '',
  }) async {
    final json = await _cgiCall(
      dio,
      gatewayIp,
      {'cmd': '3', 'method': 'GET', 'sessionId': sessionId},
      context: 'ZLT status bar',
    );

    if (!_isCgiSuccess(json)) {
      throw const MiFiAuthException(
        message: 'ZLT router requires admin login to read telemetry.',
        requiresCredentials: true,
      );
    }

    // Direct percentage fields first; fall back to 0..4 bar scale only for battery_value.
    final directPct = _firstNonEmpty(json, const [
      'battery_percentage',
      'battery_vol_percent',
    ]);
    final int batteryPercent;
    if (directPct.isNotEmpty) {
      batteryPercent = _parseDirectPercent(directPct);
    } else {
      batteryPercent = _parseBarOrPercent(
        _firstNonEmpty(json, const ['battery_value', 'battery_pers', 'battery']),
      );
    }

    final chargingState = _parseCgiCharging(
      powerExist: (json['power_exist'] ?? '').toString().trim(),
      batteryExist: (json['battery_exist'] ?? '').toString().trim(),
      isShowBattery: (json['is_show_showBattery'] ?? '').toString().trim(),
      percent: batteryPercent,
    );

    final modemState = (json['modem_main_state'] ?? '').toString().toLowerCase();
    final netTypeRaw = (json['network_type'] ?? '').toString().trim();
    final netGen = _parseNetworkType(netTypeRaw);
    final rawSignal = int.tryParse(
          _firstNonEmpty(json, const ['web_signal', 'signalbar']),
        ) ??
        0;
    final hasService = (modemState.isEmpty || modemState == 'modem_init_complete') &&
        netGen != NetworkGeneration.noService;
    final bars = hasService ? _mapFourBarScaleToFive(rawSignal) : 0;

    final showSimSpn = (json['show_sim_spn'] ?? '').toString().toLowerCase();
    final simSpn = (json['sim_spn'] ?? '').toString().trim();
    final provider = (showSimSpn == 'yes' && simSpn.isNotEmpty)
        ? simSpn
        : _firstNonEmpty(json, const [
            'network_provider',
            'network_provider_fullname',
          ]);

    final staPrimary =
        int.tryParse((json['sta_count'] ?? '0').toString().trim()) ?? 0;
    final staSecondary =
        int.tryParse((json['m_sta_count'] ?? '0').toString().trim()) ?? 0;

    final rx =
        int.tryParse((json['realtime_rx_bytes'] ?? '0').toString().trim()) ?? 0;
    final tx =
        int.tryParse((json['realtime_tx_bytes'] ?? '0').toString().trim()) ?? 0;
    final totalRx = int.tryParse(
          _firstNonEmpty(json, const ['monthly_rx_bytes', 'total_rx_bytes']),
        ) ??
        0;
    final totalTx = int.tryParse(
          _firstNonEmpty(json, const ['monthly_tx_bytes', 'total_tx_bytes']),
        ) ??
        0;
    final duration = int.tryParse(
          _firstNonEmpty(json, const ['online_time', 'realtime_time']),
        ) ??
        0;

    final model = formatZltModel(
      tzVersion: (json['tz_version'] ?? '').toString().trim(),
      browserTitle: _browserTitleByGateway[gatewayIp],
    );

    return MiFiStatus(
      battery: BatteryInfo(
        percentage: batteryPercent.clamp(0, 100),
        chargingState: chargingState,
      ),
      signal: SignalInfo(
        bars: bars.clamp(0, 5),
        networkGeneration: netGen,
        operatorName: provider.isEmpty ? null : provider,
        detectedCarrier: CarrierType.detectFromOperator(operatorName: provider),
      ),
      connectedClientsCount: staPrimary + staSecondary,
      sessionDownloadBytes: rx,
      sessionUploadBytes: tx,
      totalDownloadBytes: totalRx,
      totalUploadBytes: totalTx,
      connectionDurationSeconds: duration,
      gatewayIp: gatewayIp,
      deviceModel: model,
      fetchedAt: DateTime.now(),
    );
  }

  Future<_ZltSessionState> _loginCgi(
    Dio dio,
    String gatewayIp,
    MiFiCredentials creds,
  ) async {
    final tokenMap = await _cgiCall(
      dio,
      gatewayIp,
      const {'cmd': '99', 'method': 'GET', 'sessionId': ''},
      context: 'ZLT auth token',
    );
    final token = (tokenMap['token'] ?? '').toString();
    final passwdHash = encodeZltCgiPassword(
      password: creds.password,
      token: token,
    );

    final loginRes = await _cgiPostRaw(
      dio,
      gatewayIp,
      {
        'cmd': '100',
        'method': 'POST',
        'sessionId': '',
        'username': creds.username,
        'passwd': passwdHash,
      },
    );
    final loginMap = _tryDecodeJsonMap(loginRes?.data ?? '');
    if (loginMap != null && _isCgiSuccess(loginMap)) {
      final sessionId = (loginMap['sessionId'] ?? '').toString().trim();
      MyFiLog.d('ZLT', 'CGI login OK for user="${creds.username}"');
      return _ZltSessionState(
        mode: _ZltProtocolMode.cgiJson,
        sessionId: sessionId,
      );
    }

    MyFiLog.d(
      'ZLT',
      'CGI login FAILED for user="${creds.username}" attemptsLeft=${loginMap?['login_times']} countdown=${loginMap?['countdown']}',
    );

    final attemptsLeft = loginMap?['login_times'];
    final countdown = loginMap?['countdown'];
    final detail = countdown != null
        ? 'Account locked for ${countdown}s'
        : attemptsLeft != null
            ? 'Invalid password ($attemptsLeft attempts left)'
            : 'ZLT CGI login rejected';
    throw MiFiAuthException(
      message: 'Invalid ZLT router username or password.',
      detail: detail,
    );
  }

  Future<void> _logoutCgi(
    Dio dio,
    String gatewayIp,
    String sessionId,
  ) async {
    await _cgiPostRaw(
      dio,
      gatewayIp,
      {'cmd': '101', 'method': 'POST', 'sessionId': sessionId},
      maxWakeRetries: 0,
    );
  }

  Future<List<ConnectedClient>> _fetchConnectedClientsCgi(
    Dio dio,
    String gatewayIp,
    String sessionId,
  ) async {
    final wifiMap = await _cgiCall(
      dio,
      gatewayIp,
      {'cmd': '26', 'method': 'GET', 'sessionId': sessionId},
      context: 'ZLT Wi-Fi clients',
    );
    final clientsByMac = <String, ConnectedClient>{};

    void absorb(dynamic rawList) {
      if (rawList is! List) return;
      for (final item in rawList) {
        if (item is! Map) continue;
        final mac = (item['mac_addr'] ?? item['mac'] ?? '').toString().trim();
        if (mac.isEmpty) continue;
        final host =
            (item['hostname'] ?? item['host_name'] ?? item['name'] ?? '')
                .toString()
                .trim();
        final ip = (item['ip_addr'] ?? item['ip'] ?? '').toString().trim();
        clientsByMac[mac.toUpperCase()] = ConnectedClient(
          macAddress: mac,
          hostName: host.isEmpty ? null : host,
          ipAddress: ip.isEmpty ? null : ip,
        );
      }
    }

    absorb(wifiMap['station_list']);

    // Also include USB/cable tethered hosts when supported.
    try {
      final cableMap = await _cgiCall(
        dio,
        gatewayIp,
        {'cmd': '25', 'method': 'GET', 'sessionId': sessionId},
        context: 'ZLT cable clients',
      );
      absorb(cableMap['lan_station_list']);
    } catch (_) {}

    MyFiLog.d('ZLT', 'CGI clients fetched: ${clientsByMac.length} device(s)');
    return clientsByMac.values.toList(growable: false);
  }

  Future<List<SmsMessage>> _fetchRecentSmsCgi(
    Dio dio,
    String gatewayIp,
    String sessionId, {
    required int count,
  }) async {
    final map = await _cgiCall(
      dio,
      gatewayIp,
      {
        'cmd': '53',
        'method': 'GET',
        'page': 0,
        'data_per_page': count,
        'mem_store': 1,
        'tags': 10,
        'order_by': 'order by id desc',
        'sessionId': sessionId,
      },
      context: 'ZLT SMS inbox',
    );
    final messages = _parseSmsList(map['messages']);
    MyFiLog.d(
      'ZLT',
      'CGI SMS inbox fetched: ${messages.length} msg(s) senders=${messages.take(5).map((m) => m.sender).toList()}',
    );
    return messages;
  }

  Future<void> _sendSmsCgi(
    Dio dio,
    String gatewayIp,
    String sessionId,
    String recipient,
    String body,
  ) async {
    final map = await _cgiCall(
      dio,
      gatewayIp,
      {
        'cmd': '58',
        'method': 'POST',
        'Number': recipient,
        'sms_time': _formatSmsTime(DateTime.now()),
        'MessageBody': TelemetryFormatters.encodeUcs2Hex(body),
        'ID': '-1',
        'encode_type': 'UNICODE',
        'sessionId': sessionId,
      },
      context: 'ZLT send SMS',
    );
    MyFiLog.d(
      'ZLT',
      'CGI sendSMS to "$recipient" -> success=${_isCgiSuccess(map)}',
    );
    if (!_isCgiSuccess(map)) {
      throw const MiFiProtocolException('ZLT router failed to send SMS.');
    }
  }

  Future<String> _sendUssdCgi(
    Dio dio,
    String gatewayIp,
    String sessionId,
    String ussdCode,
  ) async {
    // Cancel any leftover USSD session first (mirrors js/sms/sms_ussd.js).
    try {
      await _cgiPostRaw(
        dio,
        gatewayIp,
        {
          'cmd': '23',
          'method': 'POST',
          'USSD_operator': 'ussd_cancel',
          'sessionId': sessionId,
        },
        maxWakeRetries: 0,
      );
    } catch (_) {}

    try {
      final sendMap = await _cgiCall(
        dio,
        gatewayIp,
        {
          'cmd': '23',
          'method': 'POST',
          'sendOrReply': 'send',
          'operator': 'ussd_send',
          'USSD_operator': 'ussd_send',
          'strUSSDCommand': ussdCode,
          'USSD_send_number': ussdCode,
          'sessionId': sessionId,
        },
        context: 'ZLT USSD send',
      );
      MyFiLog.d('ZLT', 'CGI USSD send "$ussdCode" -> success=${_isCgiSuccess(sendMap)}');
      if (!_isCgiSuccess(sendMap)) {
        throw const UssdUnsupportedException(
          detail: 'ZLT CGI USSD cmd=23 returned failure',
        );
      }

      final deadline = DateTime.now().add(_ussdPollTimeout);
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(_ussdPollInterval);
        final pollMap = await _cgiCall(
          dio,
          gatewayIp,
          {
            'cmd': '23',
            'method': 'GET',
            'USSD_operator': 'get_ussd_info',
            'sessionId': sessionId,
          },
          context: 'ZLT USSD status poll',
        );

        final flag = (pollMap['ussd_write_flag'] ?? '').toString().trim();
        MyFiLog.d('ZLT', 'CGI USSD poll "$ussdCode" write_flag=$flag');
        if (flag == '15' || flag.isEmpty) {
          continue;
        }
        if (flag == '16') {
          final dataMap = await _cgiCall(
            dio,
            gatewayIp,
            {'cmd': '29', 'method': 'GET', 'sessionId': sessionId},
            context: 'ZLT USSD response',
          );
          final rawData = (dataMap['ussd_data'] ?? '').toString().trim();
          final decoded = TelemetryFormatters.decodeUcs2Hex(rawData);
          MyFiLog.d(
            'ZLT',
            'CGI USSD "$ussdCode" reply (action=${dataMap['ussd_action']} dcs=${dataMap['ussd_dcs']}): "$decoded"',
          );
          if (decoded.isNotEmpty) {
            return decoded;
          }
          throw const UssdUnsupportedException(
            detail: 'ZLT USSD response payload was empty',
          );
        }
        if (flag == '3' || flag == '4' || flag == 'unknown') {
          throw UssdTimeoutException(
            detail: 'ZLT USSD timed out (flag=$flag)',
          );
        }
        throw UssdUnsupportedException(
          detail: 'ZLT USSD failed with write_flag=$flag',
        );
      }

      throw const UssdTimeoutException(
        detail: 'ZLT CGI USSD poll timed out',
      );
    } finally {
      try {
        await _cgiPostRaw(
          dio,
          gatewayIp,
          {
            'cmd': '23',
            'method': 'POST',
            'USSD_operator': 'ussd_cancel',
            'sessionId': sessionId,
          },
          maxWakeRetries: 0,
        );
      } catch (_) {}
    }
  }

  // ---------------------------------------------------------------------------
  // Mode B: Legacy `/reqproc/proc_get` & `/reqproc/proc_post` ZLT firmware
  // ---------------------------------------------------------------------------

  Future<List<ConnectedClient>> _fetchConnectedClientsReqproc(
    Dio dio,
    String gatewayIp,
  ) async {
    final res = await dio.get<String>(
      '${_baseUrl(gatewayIp)}$_getEndpoint',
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
  }

  Future<List<SmsMessage>> _fetchRecentSmsReqproc(
    Dio dio,
    String gatewayIp, {
    required int count,
  }) async {
    final res = await dio.get<String>(
      '${_baseUrl(gatewayIp)}$_getEndpoint',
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
    final messages = _parseSmsList(map['messages']);
    MyFiLog.d(
      'ZLT',
      'CGI SMS inbox fetched: ${messages.length} msg(s) senders=${messages.take(5).map((m) => m.sender).toList()}',
    );
    return messages;
  }

  Future<String> _sendUssdReqproc(
    Dio dio,
    String gatewayIp,
    _ZltSessionState session,
    String ussdCode,
  ) async {
    final form = <String, String>{
      'isTest': 'false',
      'goformId': 'USSD_PROCESS',
      'USSD_operator': 'ussd_send',
      'USSD_send_number': ussdCode,
      'notCallback': 'true',
      if (session.adToken != null) 'AD': session.adToken!,
    };

    final sendRes = await dio.post<String>(
      '${_baseUrl(gatewayIp)}$_postEndpoint',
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
        '${_baseUrl(gatewayIp)}$_getEndpoint',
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
  }

  Future<void> _sendSmsReqproc(
    Dio dio,
    String gatewayIp,
    _ZltSessionState session,
    String recipient,
    String body,
  ) async {
    final form = <String, String>{
      'isTest': 'false',
      'goformId': 'SEND_SMS',
      'notCallback': 'true',
      'Number': recipient,
      'sms_time': _formatSmsTime(DateTime.now()),
      'MessageBody': TelemetryFormatters.encodeUcs2Hex(body),
      'ID': '-1',
      'encode_type': 'UNICODE',
      if (session.adToken != null) 'AD': session.adToken!,
    };

    final res = await dio.post<String>(
      '${_baseUrl(gatewayIp)}$_postEndpoint',
      data: form,
      options: _headers(gatewayIp, isFormPost: true),
    );
    final map = _tryDecodeJsonMap(res.data ?? '');
    if (map != null && map['result'] == 'failure') {
      throw const MiFiProtocolException('ZLT router failed to send SMS.');
    }
  }

  Future<_ZltSessionState> _loginReqproc(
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
        '${_baseUrl(gatewayIp)}$_getEndpoint',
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
        '${_baseUrl(gatewayIp)}$_postEndpoint',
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
        return _ZltSessionState(
          mode: _ZltProtocolMode.reqproc,
          adToken: adToken,
        );
      }
    }

    throw MiFiAuthException(
      message: 'Invalid ZLT router username or password.',
      detail: 'ZLT LOGIN result: $lastResult',
    );
  }

  Future<void> _logoutReqproc(
    Dio dio,
    String gatewayIp,
    String? adToken,
  ) async {
    await dio.post<String>(
      '${_baseUrl(gatewayIp)}$_postEndpoint',
      data: <String, String>{
        'isTest': 'false',
        'goformId': 'LOGOUT',
        if (adToken != null) 'AD': adToken,
      },
      options: _headers(gatewayIp, isFormPost: true),
    );
  }

  Future<MiFiStatus> _fetchStatusReqproc(Dio dio, String gatewayIp) async {
    final res = await dio.get<String>(
      '${_baseUrl(gatewayIp)}$_getEndpoint',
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

    final directPct = (json['battery_vol_percent'] ?? '').toString().trim();
    final fallbackBat = _firstNonEmpty(json, const ['battery_pers', 'battery']);
    final hasBatteryValue = directPct.isNotEmpty || fallbackBat.isNotEmpty;
    final batteryPercent = directPct.isNotEmpty
        ? _parseDirectPercent(directPct)
        : _parseBarOrPercent(fallbackBat);

    final chargingRaw = _firstNonEmpty(json, const [
      'battery_charging',
      'battery_status',
    ]);
    final chargingState = (!hasBatteryValue && chargingRaw.isEmpty)
        ? BatteryChargingState.noBattery
        : _parseCharging(chargingRaw, batteryPercent);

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

  // ---------------------------------------------------------------------------
  // Shared session orchestration & parsing helpers
  // ---------------------------------------------------------------------------

  ({Dio dio}) _newClient() {
    final created = MiFiHttpClientFactory.create(
      adapter: _httpClientAdapter,
      allowLoopbackForTests: _allowLoopbackForTests,
    );
    return (dio: created.dio);
  }

  /// Resolves the protocol mode for [gatewayIp] if not already cached
  /// (critical after app restarts or inside background foreground-service isolates).
  Future<_ZltProtocolMode> _resolveMode(Dio dio, String gatewayIp) async {
    final cached = _modeByGateway[gatewayIp];
    if (cached != null) return cached;

    try {
      final res = await _cgiPostRaw(
        dio,
        gatewayIp,
        const {'cmd': '1', 'method': 'GET', 'sessionId': ''},
        maxWakeRetries: 2,
      );
      if (res != null && res.statusCode == 200 && res.data != null) {
        final json = _tryDecodeJsonMap(res.data!);
        if (json != null && _isCgiInitPayload(json)) {
          _modeByGateway[gatewayIp] = _ZltProtocolMode.cgiJson;
          final title = (json['tz_browser_title'] ?? '').toString().trim();
          if (title.isNotEmpty) {
            _browserTitleByGateway[gatewayIp] = title;
          }
          return _ZltProtocolMode.cgiJson;
        }
      }
    } on DioException {
      // Let subsequent call surface clean GatewayUnreachableException.
      rethrow;
    } catch (_) {}

    _modeByGateway[gatewayIp] = _ZltProtocolMode.reqproc;
    return _ZltProtocolMode.reqproc;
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
        final mode = await _resolveMode(client.dio, gatewayIp);
        session = mode == _ZltProtocolMode.cgiJson
            ? await _loginCgi(client.dio, gatewayIp, creds)
            : await _loginReqproc(client.dio, gatewayIp, creds);
        loggedIn = true;
        return await action(client.dio, session);
      } on DioException catch (e) {
        throw _mapDioError(e, gatewayIp);
      } finally {
        if (loggedIn && session != null) {
          try {
            if (session.mode == _ZltProtocolMode.cgiJson) {
              await _logoutCgi(client.dio, gatewayIp, session.sessionId ?? '');
            } else {
              await _logoutReqproc(client.dio, gatewayIp, session.adToken);
            }
          } catch (_) {}
        }
        client.dio.close();
      }
    });
  }

  /// Computes `sha256(token + password)` lowercase hex for `/cgi-bin/http.cgi` login (`cmd: "100"`).
  static String encodeZltCgiPassword({
    required String password,
    required String token,
  }) {
    return sha256.convert(utf8.encode('$token$password')).toString();
  }

  /// Computes `base64(sha256(nonce + password))` used by legacy `/reqproc` nonce builds.
  static String encodeZltNoncePassword({
    required String password,
    required String nonce,
  }) {
    final digest = sha256.convert(utf8.encode('$nonce$password')).toString();
    return base64Encode(utf8.encode(digest));
  }

  /// Formats a clean concise device model string from `tz_version` / `tz_browser_title`.
  /// Example: `tz_version = "M80PLUS_4.01.06"` -> `"ZLT M80 PLUS"`.
  static String formatZltModel({String? tzVersion, String? browserTitle}) {
    final version = (tzVersion ?? '').trim();
    if (version.isNotEmpty) {
      var model = version.split('_').first.trim();
      for (final suffix in const ['PRO', 'MAX', 'PLUS']) {
        if (model.toUpperCase().contains(suffix) &&
            !model.toUpperCase().contains(' $suffix')) {
          final idx = model.toUpperCase().indexOf(suffix);
          model = '${model.substring(0, idx)} ${model.substring(idx)}';
        }
      }
      if (model.isNotEmpty) {
        return model.toUpperCase().startsWith('ZLT') ? model : 'ZLT $model';
      }
    }
    final title = (browserTitle ?? '').trim();
    if (title.isNotEmpty) {
      final zltIdx = title.toUpperCase().indexOf('ZLT ');
      if (zltIdx >= 0) return title.substring(zltIdx).trim();
      return title;
    }
    return 'ZLT MiFi';
  }

  static bool _isCgiSuccess(Map<String, dynamic> json) {
    final val = json['success'];
    return val == true || val == 1 || val == '1' || val == 'true';
  }

  static bool _isCgiInitPayload(Map<String, dynamic> json) {
    if (!_isCgiSuccess(json)) return false;
    return json['cmd'] == 1 ||
        json['cmd'] == '1' ||
        json.containsKey('tz_browser_title') ||
        json.containsKey('tz_web_page_hide') ||
        json.containsKey('tz_version_type');
  }

  static List<SmsMessage> _parseSmsList(dynamic rawMessages) {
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
  }

  static String _formatSmsTime(DateTime now) {
    return '${(now.year % 100).toString().padLeft(2, '0')};'
        '${now.month.toString().padLeft(2, '0')};'
        '${now.day.toString().padLeft(2, '0')};'
        '${now.hour.toString().padLeft(2, '0')};'
        '${now.minute.toString().padLeft(2, '0')};'
        '${now.second.toString().padLeft(2, '0')};+1';
  }

  static String _firstNonEmpty(Map<String, dynamic> map, List<String> keys) {
    for (final k in keys) {
      final v = map[k]?.toString().trim() ?? '';
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  static int _parseDirectPercent(String raw) {
    final parsed = int.tryParse(raw.replaceAll('%', '').trim());
    if (parsed == null) return 0;
    return parsed.clamp(0, 100);
  }

  static int _parseBarOrPercent(String raw) {
    final parsed = int.tryParse(raw.replaceAll('%', '').trim());
    if (parsed == null) return 0;
    if (parsed >= 0 && parsed <= 4) return parsed * 25;
    return parsed.clamp(0, 100);
  }

  static int _mapFourBarScaleToFive(int raw) {
    return switch (raw) {
      <= 0 => 0,
      1 => 1,
      2 => 3,
      3 => 4,
      _ => 5,
    };
  }

  static BatteryChargingState _parseCgiCharging({
    required String powerExist,
    required String batteryExist,
    String isShowBattery = '',
    required int percent,
  }) {
    if (batteryExist == '0' || isShowBattery.toLowerCase() == 'no') {
      return BatteryChargingState.noBattery;
    }
    if (powerExist == '1') {
      return percent >= 100
          ? BatteryChargingState.full
          : BatteryChargingState.charging;
    }
    if (powerExist == '0') {
      return BatteryChargingState.discharging;
    }
    return BatteryChargingState.unknown;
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
      case '-1':
      case 'no_battery':
      case 'none':
        return BatteryChargingState.noBattery;
      default:
        return BatteryChargingState.unknown;
    }
  }

  static NetworkGeneration _parseNetworkType(String raw) {
    final upper = raw.trim().toUpperCase();
    if (upper.isEmpty ||
        upper == 'NO_SERVICE' ||
        upper == 'NO SERVICE' ||
        upper == 'LIMITED_SERVICE' ||
        upper == 'LIMITED SERVICE') {
      return NetworkGeneration.noService;
    }
    if (upper.contains('5G') || upper.contains('NR') || upper.contains('ENDC')) {
      return NetworkGeneration.fiveG;
    }
    if (upper.contains('LTE_CA') || upper.contains('4G+')) {
      return NetworkGeneration.fourGPlus;
    }
    if (upper.contains('LTE') ||
        upper.contains('4G') ||
        upper == 'FDD' ||
        upper == 'TDD') {
      return NetworkGeneration.fourG;
    }
    if (upper.contains('WCDMA') ||
        upper.contains('HSPA') ||
        upper.contains('HSDPA') ||
        upper.contains('HSUPA') ||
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

  static String _redactZltSensitive(String raw) {
    return raw.replaceAllMapped(
      RegExp(
        r'"(imei|ziccid|tz_sn_code|wifi_mac|sessionId|token|passwd)"\s*:\s*"[^"]*"',
        caseSensitive: false,
      ),
      (m) => '"${m.group(1)}":"[REDACTED]"',
    );
  }

  Options _headers(
    String gatewayIp, {
    bool isFormPost = false,
    String? scheme,
  }) {
    final s = scheme ?? _schemeByGateway[gatewayIp] ?? 'http';
    return Options(
      headers: {
        'Referer': '$s://$gatewayIp/index.html',
        'Origin': '$s://$gatewayIp',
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
  const _ZltSessionState({
    required this.mode,
    this.adToken,
    this.sessionId,
  });

  final _ZltProtocolMode mode;
  final String? adToken;
  final String? sessionId;
}
