import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:xml/xml.dart';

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

/// Hardware driver for Huawei HiLink / E-series MiFi routers (Section 5.2).
///
/// Supports XML endpoints, `SesTokInfo` session cookies, `__RequestVerificationToken`
/// CSRF rotation, both `password_type=4` (SHA-256 + Base64) and legacy Base64 login,
/// and enforces ephemeral single-session login -> execute -> logout via [AsyncMutex].
class HuaweiHiLinkDriver implements MiFiDriver {
  HuaweiHiLinkDriver({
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
  MiFiDriverType get driverType => MiFiDriverType.huaweiHiLink;

  @override
  Future<bool> probe(String gatewayIp) async {
    final client = _newClient();
    try {
      final res = await client.dio.get<String>(
        'http://$gatewayIp/api/webserver/SesTokInfo',
      );
      MyFiLog.d(
        'Huawei',
        'probe SesTokInfo HTTP ${res.statusCode} len=${res.data?.length ?? 0}',
      );
      if (res.statusCode != 200 || res.data == null) return false;
      final doc = _tryParseXml(res.data!);
      if (doc == null) return false;
      final hasSes = _xmlText(doc, 'SesInfo') != null;
      final hasTok = _xmlText(doc, 'TokInfo') != null;
      return hasSes || hasTok;
    } catch (e) {
      MyFiLog.d('Huawei', 'probe exception: $e');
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
      final session = await _fetchSesTokInfo(client.dio, gatewayIp);
      final statusResult = await _fetchStatusEndpoints(
        client.dio,
        gatewayIp,
        session.cookie,
      );
      return statusResult;
    } on MiFiAuthException {
      if (credentials == null || credentials.isEmpty) rethrow;
      // Fallback: ephemeral authenticated poll when firmware locks /monitoring/status.
      return _withAuthenticatedSession(
        gatewayIp,
        credentials,
        (dio, state) => _fetchStatusEndpoints(dio, gatewayIp, state.cookie),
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
    return _withAuthenticatedSession(gatewayIp, creds, (dio, state) async {
      final res = await dio.get<String>(
        'http://$gatewayIp/api/wlan/host-list',
        options: _headers(cookie: state.cookie),
      );
      final doc = _parseXmlOrThrow(res.data, 'Connected clients');
      _throwIfHuaweiError(doc);

      final hosts = doc.findAllElements('Host');
      final clients = <ConnectedClient>[];
      for (final host in hosts) {
        final mac = _childText(host, 'MacAddress') ?? '';
        if (mac.isEmpty) continue;
        final ipRaw = _childText(host, 'IpAddress');
        final ip = ipRaw?.split(';').first.trim();
        final name = _childText(host, 'HostName');
        final assocTime = int.tryParse(_childText(host, 'AssociatedTime') ?? '');
        clients.add(
          ConnectedClient(
            macAddress: mac,
            hostName: name,
            ipAddress: ip,
            connectedDurationSeconds: assocTime,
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
    return _withAuthenticatedSession(gatewayIp, creds, (dio, state) async {
      final payload =
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<request>'
          '<PageIndex>1</PageIndex>'
          '<ReadCount>$count</ReadCount>'
          '<BoxType>1</BoxType>'
          '<SortType>0</SortType>'
          '<Ascending>0</Ascending>'
          '<UnreadPreferred>0</UnreadPreferred>'
          '</request>';

      final res = await dio.post<String>(
        'http://$gatewayIp/api/sms/sms-list',
        data: payload,
        options: _headers(
          cookie: state.cookie,
          token: state.token,
          isXmlPost: true,
        ),
      );
      _updateRotatedToken(res, state);

      final doc = _parseXmlOrThrow(res.data, 'SMS list');
      _throwIfHuaweiError(doc);

      final messages = <SmsMessage>[];
      for (final node in doc.findAllElements('Message')) {
        final id = _childText(node, 'Index') ?? '';
        final sender = _childText(node, 'Phone') ?? 'Unknown';
        final content = _childText(node, 'Content') ?? '';
        final rawDate = _childText(node, 'Date') ?? '';
        final smstat = _childText(node, 'Smstat') ?? '1';
        messages.add(
          SmsMessage(
            id: id.isEmpty ? '${sender}_${rawDate.hashCode}' : id,
            sender: sender,
            body: content,
            receivedAt: _parseHuaweiDate(rawDate),
            isRead: smstat != '0',
          ),
        );
      }
      return messages;
    });
  }

  @override
  Future<String> sendUssd(
    String gatewayIp,
    MiFiCredentials creds,
    String ussdCode,
  ) {
    return _withAuthenticatedSession(gatewayIp, creds, (dio, state) async {
      final escapedCode = _escapeXml(ussdCode);
      final sendXml =
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<request>'
          '<content>$escapedCode</content>'
          '<codeType>CodeType</codeType>'
          '<timeout></timeout>'
          '</request>';

      final sendRes = await dio.post<String>(
        'http://$gatewayIp/api/ussd/send',
        data: sendXml,
        options: _headers(
          cookie: state.cookie,
          token: state.token,
          isXmlPost: true,
        ),
      );
      _updateRotatedToken(sendRes, state);
      final sendDoc = _parseXmlOrThrow(sendRes.data, 'USSD send');
      final sendErr = _extractHuaweiErrorCode(sendDoc);
      if (sendErr != null) {
        if (sendErr == '100002' || sendErr == '111019') {
          throw UssdUnsupportedException(detail: 'Huawei error $sendErr');
        }
        _throwIfHuaweiError(sendDoc);
      }

      final deadline = DateTime.now().add(_ussdPollTimeout);
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(_ussdPollInterval);
        final getRes = await dio.get<String>(
          'http://$gatewayIp/api/ussd/get',
          options: _headers(cookie: state.cookie),
        );
        final getDoc = _tryParseXml(getRes.data ?? '');
        if (getDoc == null) continue;

        final errCode = _extractHuaweiErrorCode(getDoc);
        if (errCode == '111019') {
          // Still waiting for network response
          continue;
        }
        if (errCode == '100002') {
          throw UssdUnsupportedException(detail: 'Huawei USSD get error $errCode');
        }
        final content = _xmlText(getDoc, 'content')?.trim();
        if (content != null && content.isNotEmpty) {
          return content;
        }
      }
      throw const UssdTimeoutException(
        detail: 'Huawei /api/ussd/get timed out after 12 seconds',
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
    return _withAuthenticatedSession(gatewayIp, creds, (dio, state) async {
      final now = DateTime.now();
      final formattedDate =
          '${now.year.toString().padLeft(4, '0')}-'
          '${now.month.toString().padLeft(2, '0')}-'
          '${now.day.toString().padLeft(2, '0')} '
          '${now.hour.toString().padLeft(2, '0')}:'
          '${now.minute.toString().padLeft(2, '0')}:'
          '${now.second.toString().padLeft(2, '0')}';

      final payload =
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<request>'
          '<Index>-1</Index>'
          '<Phones><Phone>${_escapeXml(recipient)}</Phone></Phones>'
          '<Sca></Sca>'
          '<Content>${_escapeXml(body)}</Content>'
          '<Length>${body.length}</Length>'
          '<Reserved>1</Reserved>'
          '<Date>$formattedDate</Date>'
          '</request>';

      final res = await dio.post<String>(
        'http://$gatewayIp/api/sms/send-sms',
        data: payload,
        options: _headers(
          cookie: state.cookie,
          token: state.token,
          isXmlPost: true,
        ),
      );
      _updateRotatedToken(res, state);
      final doc = _parseXmlOrThrow(res.data, 'SMS send');
      _throwIfHuaweiError(doc);
    });
  }

  @override
  Future<void> logout(String gatewayIp) async {
    final client = _newClient();
    try {
      final session = await _fetchSesTokInfo(client.dio, gatewayIp);
      await _logoutWithSession(client.dio, gatewayIp, session);
    } catch (_) {
      // Best-effort stateless logout
    } finally {
      client.dio.close();
    }
  }

  @override
  Future<String> runDiagnosticProbe(String gatewayIp) async {
    final client = _newClient();
    final buffer = StringBuffer();
    try {
      final sesRes = await client.dio.get<String>(
        'http://$gatewayIp/api/webserver/SesTokInfo',
      );
      buffer.writeln(
        'GET /api/webserver/SesTokInfo -> HTTP ${sesRes.statusCode}',
      );
      final session = _parseSesTokResponse(sesRes.data ?? '');
      buffer.writeln(
        '  SessionCookiePresent=${session.cookie.isNotEmpty}, CsrfTokenPresent=${session.token.isNotEmpty}',
      );

      final statusRes = await client.dio.get<String>(
        'http://$gatewayIp/api/monitoring/status',
        options: _headers(cookie: session.cookie),
      );
      buffer.writeln(
        'GET /api/monitoring/status -> HTTP ${statusRes.statusCode}',
      );
      buffer.writeln(
        TelemetryFormatters.redactSensitiveText(statusRes.data ?? ''),
      );

      final plmnRes = await client.dio.get<String>(
        'http://$gatewayIp/api/net/current-plmn',
        options: _headers(cookie: session.cookie),
      );
      buffer.writeln('GET /api/net/current-plmn -> HTTP ${plmnRes.statusCode}');
      buffer.writeln(
        TelemetryFormatters.redactSensitiveText(plmnRes.data ?? ''),
      );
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
  // Internal ephemeral session & protocol helpers
  // ---------------------------------------------------------------------------

  ({Dio dio}) _newClient() {
    final created = MiFiHttpClientFactory.create(
      adapter: _httpClientAdapter,
      allowLoopbackForTests: _allowLoopbackForTests,
    );
    return (dio: created.dio);
  }

  /// Ephemeral Session Rule (Section 5.4) + Concurrency Mutex (NFR-03):
  /// Acquire lock -> Login -> Execute Action -> Always Logout -> Release lock.
  Future<T> _withAuthenticatedSession<T>(
    String gatewayIp,
    MiFiCredentials creds,
    Future<T> Function(Dio dio, _HuaweiSessionState state) action,
  ) {
    return _sessionMutex.synchronized(() async {
      final client = _newClient();
      _HuaweiSessionState? session;
      var loggedIn = false;
      try {
        session = await _login(client.dio, gatewayIp, creds);
        loggedIn = true;
        return await action(client.dio, session);
      } on DioException catch (e) {
        throw _mapDioError(e, gatewayIp);
      } finally {
        if (loggedIn && session != null) {
          try {
            await _logoutWithSession(client.dio, gatewayIp, session);
          } catch (_) {
            // Never mask the original result if logout fails
          }
        }
        client.dio.close();
      }
    });
  }

  Future<_HuaweiSessionState> _fetchSesTokInfo(
    Dio dio,
    String gatewayIp,
  ) async {
    final res = await dio.get<String>(
      'http://$gatewayIp/api/webserver/SesTokInfo',
    );
    if (res.statusCode != 200 || res.data == null) {
      throw GatewayUnreachableException(
        gatewayIp: gatewayIp,
        detail: 'SesTokInfo returned HTTP ${res.statusCode}',
      );
    }
    return _parseSesTokResponse(res.data!);
  }

  _HuaweiSessionState _parseSesTokResponse(String xmlStr) {
    final doc = _tryParseXml(xmlStr);
    final sesInfo = doc == null ? '' : (_xmlText(doc, 'SesInfo') ?? '');
    final tokInfo = doc == null ? '' : (_xmlText(doc, 'TokInfo') ?? '');
    return _HuaweiSessionState(cookie: sesInfo, token: tokInfo);
  }

  Future<_HuaweiSessionState> _login(
    Dio dio,
    String gatewayIp,
    MiFiCredentials creds,
  ) async {
    final state = await _fetchSesTokInfo(dio, gatewayIp);

    // Check password_type via /api/user/state-login (default to 4 on modern HiLink)
    var passwordType = 4;
    try {
      final loginStateRes = await dio.get<String>(
        'http://$gatewayIp/api/user/state-login',
        options: _headers(cookie: state.cookie),
      );
      final loginStateDoc = _tryParseXml(loginStateRes.data ?? '');
      final rawType =
          loginStateDoc == null ? null : _xmlText(loginStateDoc, 'password_type');
      passwordType = int.tryParse(rawType ?? '') ?? 4;
    } catch (_) {
      passwordType = 4;
    }

    final encodedPassword = encodeHuaweiPassword(
      username: creds.username,
      password: creds.password,
      token: state.token,
      passwordType: passwordType,
    );

    final loginXml =
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<request>'
        '<Username>${_escapeXml(creds.username)}</Username>'
        '<Password>$encodedPassword</Password>'
        '<password_type>$passwordType</password_type>'
        '</request>';

    final res = await dio.post<String>(
      'http://$gatewayIp/api/user/login',
      data: loginXml,
      options: _headers(
        cookie: state.cookie,
        token: state.token,
        isXmlPost: true,
      ),
    );

    // Capture updated SessionID cookie and rotated CSRF token
    final setCookie = res.headers['set-cookie'];
    if (setCookie != null && setCookie.isNotEmpty) {
      final cookiePair = setCookie.first.split(';').first.trim();
      if (cookiePair.isNotEmpty) {
        state.cookie = cookiePair;
      }
    }
    _updateRotatedToken(res, state);

    final doc = _parseXmlOrThrow(res.data, 'Huawei login');
    final errCode = _extractHuaweiErrorCode(doc);
    if (errCode != null) {
      throw MiFiAuthException(
        message: errCode == '108007'
            ? 'Too many failed login attempts. Wait a few minutes and try again.'
            : 'Invalid router username or password.',
        detail: 'Huawei login error code: $errCode',
      );
    }

    // Refresh token after login if header didn't include one
    if (state.token.isEmpty) {
      try {
        final refreshed = await _fetchSesTokInfo(dio, gatewayIp);
        if (refreshed.token.isNotEmpty) state.token = refreshed.token;
        if (refreshed.cookie.isNotEmpty) state.cookie = refreshed.cookie;
      } catch (_) {}
    }

    return state;
  }

  Future<void> _logoutWithSession(
    Dio dio,
    String gatewayIp,
    _HuaweiSessionState state,
  ) async {
    const logoutXml =
        '<?xml version="1.0" encoding="UTF-8"?><request><Logout>1</Logout></request>';
    await dio.post<String>(
      'http://$gatewayIp/api/user/logout',
      data: logoutXml,
      options: _headers(
        cookie: state.cookie,
        token: state.token,
        isXmlPost: true,
      ),
    );
  }

  Future<MiFiStatus> _fetchStatusEndpoints(
    Dio dio,
    String gatewayIp,
    String cookie,
  ) async {
    final statusRes = await dio.get<String>(
      'http://$gatewayIp/api/monitoring/status',
      options: _headers(cookie: cookie),
    );
    final statusDoc = _parseXmlOrThrow(statusRes.data, 'Monitoring status');
    _throwIfHuaweiError(statusDoc);

    final batteryPercent =
        int.tryParse(_xmlText(statusDoc, 'BatteryPercent') ?? '') ?? 0;
    final batteryStatusRaw = _xmlText(statusDoc, 'BatteryStatus') ?? '';
    final signalIcon =
        int.tryParse(_xmlText(statusDoc, 'SignalIcon') ?? '') ?? 0;
    final networkTypeCode =
        int.tryParse(_xmlText(statusDoc, 'CurrentNetworkType') ?? '') ?? 0;
    final wifiUsers =
        int.tryParse(_xmlText(statusDoc, 'CurrentWifiUser') ?? '') ?? 0;

    // Traffic statistics (best-effort; do not fail whole poll if unavailable)
    var curDown = 0;
    var curUp = 0;
    var totDown = 0;
    var totUp = 0;
    var connectTime = 0;
    try {
      final trafficRes = await dio.get<String>(
        'http://$gatewayIp/api/monitoring/traffic-statistics',
        options: _headers(cookie: cookie),
      );
      final trafficDoc = _tryParseXml(trafficRes.data ?? '');
      if (trafficDoc != null && _extractHuaweiErrorCode(trafficDoc) == null) {
        curDown = int.tryParse(_xmlText(trafficDoc, 'CurrentDownload') ?? '') ?? 0;
        curUp = int.tryParse(_xmlText(trafficDoc, 'CurrentUpload') ?? '') ?? 0;
        totDown = int.tryParse(_xmlText(trafficDoc, 'TotalDownload') ?? '') ?? 0;
        totUp = int.tryParse(_xmlText(trafficDoc, 'TotalUpload') ?? '') ?? 0;
        connectTime =
            int.tryParse(_xmlText(trafficDoc, 'CurrentConnectTime') ?? '') ?? 0;
      }
    } catch (_) {}

    // Carrier PLMN (best-effort)
    String? operatorName;
    String? plmnNumeric;
    try {
      final plmnRes = await dio.get<String>(
        'http://$gatewayIp/api/net/current-plmn',
        options: _headers(cookie: cookie),
      );
      final plmnDoc = _tryParseXml(plmnRes.data ?? '');
      if (plmnDoc != null && _extractHuaweiErrorCode(plmnDoc) == null) {
        operatorName =
            _xmlText(plmnDoc, 'FullName') ?? _xmlText(plmnDoc, 'ShortName');
        plmnNumeric = _xmlText(plmnDoc, 'Numeric');
      }
    } catch (_) {}

    // Device model (best-effort)
    String? deviceModel;
    try {
      final devRes = await dio.get<String>(
        'http://$gatewayIp/api/device/basic_information',
        options: _headers(cookie: cookie),
      );
      final devDoc = _tryParseXml(devRes.data ?? '');
      if (devDoc != null && _extractHuaweiErrorCode(devDoc) == null) {
        deviceModel = _xmlText(devDoc, 'devicename');
      }
    } catch (_) {}

    final chargingState = _parseBatteryState(batteryStatusRaw, batteryPercent);
    final carrier = CarrierType.detectFromOperator(
      operatorName: operatorName,
      plmnNumeric: plmnNumeric,
    );

    return MiFiStatus(
      battery: BatteryInfo(
        percentage: batteryPercent.clamp(0, 100),
        chargingState: chargingState,
      ),
      signal: SignalInfo(
        bars: signalIcon.clamp(0, 5),
        networkGeneration: _parseHuaweiNetworkType(networkTypeCode),
        operatorName: operatorName,
        plmnNumeric: plmnNumeric,
        detectedCarrier: carrier,
      ),
      connectedClientsCount: wifiUsers,
      sessionDownloadBytes: curDown,
      sessionUploadBytes: curUp,
      totalDownloadBytes: totDown,
      totalUploadBytes: totUp,
      connectionDurationSeconds: connectTime,
      gatewayIp: gatewayIp,
      deviceModel: deviceModel,
      fetchedAt: DateTime.now(),
    );
  }

  /// Pure Huawei HiLink password encoder (exposed for deterministic unit testing).
  static String encodeHuaweiPassword({
    required String username,
    required String password,
    required String token,
    required int passwordType,
  }) {
    if (passwordType == 4) {
      final passShaHex = sha256.convert(utf8.encode(password)).toString();
      final passBase64 = base64Encode(utf8.encode(passShaHex));
      final combined = '$username$passBase64$token';
      final finalShaHex = sha256.convert(utf8.encode(combined)).toString();
      return base64Encode(utf8.encode(finalShaHex));
    }
    return base64Encode(utf8.encode(password));
  }

  static BatteryChargingState _parseBatteryState(String raw, int percent) {
    switch (raw.trim()) {
      case '1':
        return percent >= 100
            ? BatteryChargingState.full
            : BatteryChargingState.charging;
      case '0':
        return BatteryChargingState.discharging;
      case '2':
        return BatteryChargingState.noBattery;
      default:
        return BatteryChargingState.unknown;
    }
  }

  static NetworkGeneration _parseHuaweiNetworkType(int code) {
    if (code == 0) return NetworkGeneration.noService;
    if (code >= 1 && code <= 3) return NetworkGeneration.twoG;
    if (code >= 4 && code <= 18) return NetworkGeneration.threeG;
    if (code == 19) return NetworkGeneration.fourG;
    if (code == 101) return NetworkGeneration.fourGPlus;
    if (code == 111 || code == 112 || code == 1011) {
      return NetworkGeneration.fiveG;
    }
    return NetworkGeneration.unknown;
  }

  static Options _headers({
    required String cookie,
    String? token,
    bool isXmlPost = false,
  }) {
    final map = <String, dynamic>{
      'X-Requested-With': 'XMLHttpRequest',
    };
    if (cookie.isNotEmpty) {
      map['Cookie'] = cookie;
    }
    if (token != null && token.isNotEmpty) {
      map['__RequestVerificationToken'] = token;
    }
    if (isXmlPost) {
      map['Content-Type'] = 'application/x-www-form-urlencoded; charset=UTF-8';
    }
    return Options(headers: map);
  }

  static void _updateRotatedToken(
    Response<String> res,
    _HuaweiSessionState state,
  ) {
    final headerValues = res.headers['__requestverificationtoken'] ??
        res.headers['__RequestVerificationToken'] ??
        res.headers['__requestverificationtokenone'];
    if (headerValues != null && headerValues.isNotEmpty) {
      final raw = headerValues.first.trim();
      final nextToken = raw.contains('#') ? raw.split('#').first.trim() : raw;
      if (nextToken.isNotEmpty) {
        state.token = nextToken;
      }
    }
  }

  static XmlDocument? _tryParseXml(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      return XmlDocument.parse(raw);
    } catch (_) {
      return null;
    }
  }

  static XmlDocument _parseXmlOrThrow(String? raw, String context) {
    final doc = _tryParseXml(raw ?? '');
    if (doc == null) {
      throw MiFiProtocolException(
        'Unexpected response from Huawei router while loading $context.',
      );
    }
    return doc;
  }

  static String? _xmlText(XmlDocument doc, String tag) {
    final elements = doc.findAllElements(tag);
    if (elements.isEmpty) return null;
    final text = elements.first.innerText.trim();
    return text.isEmpty ? null : text;
  }

  static String? _childText(XmlElement parent, String tag) {
    final elements = parent.findElements(tag);
    if (elements.isEmpty) return null;
    final text = elements.first.innerText.trim();
    return text.isEmpty ? null : text;
  }

  static String? _extractHuaweiErrorCode(XmlDocument doc) {
    if (doc.rootElement.name.local != 'error') return null;
    return _xmlText(doc, 'code') ?? 'unknown';
  }

  static void _throwIfHuaweiError(XmlDocument doc) {
    final code = _extractHuaweiErrorCode(doc);
    if (code == null) return;
    if (code == '100003' || code == '125002' || code == '125003') {
      throw MiFiAuthException(
        message: 'Router requires admin login to access this feature.',
        detail: 'Huawei auth error $code',
        requiresCredentials: true,
      );
    }
    throw MiFiProtocolException(
      'Router returned error code $code.',
      errorCode: code,
    );
  }

  static DateTime _parseHuaweiDate(String raw) {
    final normalized = raw.trim().replaceAll('/', '-').replaceFirst(' ', 'T');
    return DateTime.tryParse(normalized) ?? DateTime.now();
  }

  static String _escapeXml(String input) {
    return input
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

  static MiFiException _mapDioError(DioException e, String gatewayIp) {
    if (e.error is MiFiException) return e.error as MiFiException;
    return GatewayUnreachableException(
      gatewayIp: gatewayIp,
      detail: e.type.name,
    );
  }
}

class _HuaweiSessionState {
  _HuaweiSessionState({required this.cookie, required this.token});

  String cookie;
  String token;
}
