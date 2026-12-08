import 'dart:convert';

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

/// Hardware driver for Alcatel / TCL LinkZone & LinkHub portable routers
/// (MW40, MW41, MW42, MW45, EE40, HH40, HH70).
///
/// Uses the JSON-RPC 2.0 endpoint `POST /jrd/webapi` with TCL verification
/// headers (`_TclRequestVerificationKey` and `_TclRequestVerificationToken`)
/// and enforces ephemeral login -> execute -> logout via [AsyncMutex].
class AlcatelDriver implements MiFiDriver {
  AlcatelDriver({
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

  static const _apiPath = '/jrd/webapi';
  // Standard public TCL/Alcatel LinkZone client key used by the web SPA
  static const _defaultVerificationKey =
      'KSDHSDFOGQ5W67UI564564564564564564564564564564564564564564564564';

  @override
  MiFiDriverType get driverType => MiFiDriverType.alcatelLinkZone;

  @override
  Future<bool> probe(String gatewayIp) async {
    final client = _newClient();
    try {
      final res = await _rpc(
        client.dio,
        gatewayIp,
        method: 'GetSystemStatus',
      );
      return res != null &&
          (res.containsKey('bat_cap') ||
              res.containsKey('chg_state') ||
              res.containsKey('SignalStrength') ||
              res.containsKey('NetworkName') ||
              res.containsKey('TotalConnNum'));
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
      final result = await _rpc(
        client.dio,
        gatewayIp,
        method: 'GetSystemStatus',
      );
      if (result == null) {
        if (credentials != null && !credentials.isEmpty) {
          return _withAuthenticatedSession(
            gatewayIp,
            credentials,
            (dio, token) => _fetchStatusWithToken(dio, gatewayIp, token),
          );
        }
        throw const MiFiAuthException(
          message: 'Alcatel router requires admin login to read telemetry.',
          requiresCredentials: true,
        );
      }
      return _parseStatus(client.dio, gatewayIp, result, null);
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
      final res = await _rpc(
        dio,
        gatewayIp,
        method: 'GetConnectedDeviceList',
        token: token,
      );
      final list = res?['ConnectedList'];
      if (list is! List) return const [];

      final clients = <ConnectedClient>[];
      for (final item in list) {
        if (item is! Map) continue;
        final mac = (item['MacAddress'] ?? '').toString().trim();
        if (mac.isEmpty) continue;
        final name = (item['DeviceName'] ?? '').toString().trim();
        final ip = (item['IPAddress'] ?? '').toString().trim();
        final assoc = int.tryParse((item['AssociationTime'] ?? '').toString());
        clients.add(
          ConnectedClient(
            macAddress: mac,
            hostName: name.isEmpty ? null : name,
            ipAddress: ip.isEmpty ? null : ip,
            connectedDurationSeconds: assoc,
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
      final res = await _rpc(
        dio,
        gatewayIp,
        method: 'GetSMSContactList',
        params: {'Page': 0},
        token: token,
      );
      final rawList = res?['SMSContactList'] ?? res?['SMSList'];
      if (rawList is! List) return const [];

      final messages = <SmsMessage>[];
      for (final item in rawList.take(count)) {
        if (item is! Map) continue;
        final id = (item['SMSId'] ?? item['ContactId'] ?? '').toString();
        final phones = item['PhoneNumber'];
        final sender = phones is List && phones.isNotEmpty
            ? phones.first.toString()
            : (phones ?? 'Unknown').toString();
        final body = (item['SMSContent'] ?? '').toString();
        final rawTime = (item['SMSTime'] ?? '').toString();
        final unread = (item['UnreadCount'] ?? 0);
        messages.add(
          SmsMessage(
            id: id.isEmpty ? '${sender}_${rawTime.hashCode}' : id,
            sender: sender,
            body: body,
            receivedAt:
                DateTime.tryParse(rawTime.replaceFirst(' ', 'T')) ??
                    DateTime.now(),
            isRead: unread == 0 || unread == '0',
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
    return _withAuthenticatedSession(gatewayIp, creds, (dio, token) async {
      final sendRes = await _rpc(
        dio,
        gatewayIp,
        method: 'SendUSSD',
        params: {'UssdContent': ussdCode, 'UssdType': 1},
        token: token,
      );
      if (sendRes == null) {
        throw const UssdUnsupportedException(
          detail: 'Alcatel SendUSSD returned null/error',
        );
      }

      final deadline = DateTime.now().add(_ussdPollTimeout);
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(_ussdPollInterval);
        final poll = await _rpc(
          dio,
          gatewayIp,
          method: 'GetUSSDSendResult',
          token: token,
        );
        final content = (poll?['UssdContent'] ?? '').toString().trim();
        final state = int.tryParse((poll?['SendState'] ?? '0').toString()) ?? 0;
        if (content.isNotEmpty && state == 2) {
          return content;
        }
        if (state == 3) {
          throw const UssdUnsupportedException(
            detail: 'Alcatel USSD returned failure state 3',
          );
        }
      }
      throw const UssdTimeoutException(
        detail: 'Alcatel GetUSSDSendResult timed out',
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
    return _withAuthenticatedSession(gatewayIp, creds, (dio, token) async {
      final now = DateTime.now();
      final formatted =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
          '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';

      final res = await _rpc(
        dio,
        gatewayIp,
        method: 'SendSMS',
        params: {
          'SMSId': -1,
          'SMSContent': body,
          'PhoneNumber': [recipient],
          'SMSTime': formatted,
        },
        token: token,
      );
      if (res == null) {
        throw const MiFiProtocolException('Alcatel router failed to send SMS.');
      }
    });
  }

  @override
  Future<void> logout(String gatewayIp) async {
    final client = _newClient();
    try {
      await _rpc(client.dio, gatewayIp, method: 'Logout');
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
      final res = await _rpc(client.dio, gatewayIp, method: 'GetSystemStatus');
      buffer.writeln('POST $_apiPath (GetSystemStatus)');
      buffer.writeln(TelemetryFormatters.redactSensitiveText(jsonEncode(res)));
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
  // Internal JSON-RPC helpers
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
    Future<T> Function(Dio dio, String? token) action,
  ) {
    return _sessionMutex.synchronized(() async {
      final client = _newClient();
      String? token;
      var loggedIn = false;
      try {
        final loginRes = await _rpc(
          client.dio,
          gatewayIp,
          method: 'Login',
          params: {
            'UserName': creds.username,
            'Password': creds.password,
          },
        );
        if (loginRes == null || loginRes['token'] == null && loginRes['error'] != null) {
          throw const MiFiAuthException(
            message: 'Invalid Alcatel / TCL admin credentials.',
          );
        }
        token = loginRes['token']?.toString();
        loggedIn = true;
        return await action(client.dio, token);
      } on DioException catch (e) {
        throw _mapDioError(e, gatewayIp);
      } finally {
        if (loggedIn) {
          try {
            await _rpc(
              client.dio,
              gatewayIp,
              method: 'Logout',
              token: token,
            );
          } catch (_) {}
        }
        client.dio.close();
      }
    });
  }

  Future<MiFiStatus> _fetchStatusWithToken(
    Dio dio,
    String gatewayIp,
    String? token,
  ) async {
    final result = await _rpc(
      dio,
      gatewayIp,
      method: 'GetSystemStatus',
      token: token,
    );
    if (result == null) {
      throw const MiFiProtocolException(
        'Alcatel GetSystemStatus returned an empty result.',
      );
    }
    return _parseStatus(dio, gatewayIp, result, token);
  }

  Future<MiFiStatus> _parseStatus(
    Dio dio,
    String gatewayIp,
    Map<String, dynamic> sys,
    String? token,
  ) async {
    final batCap = int.tryParse((sys['bat_cap'] ?? '0').toString()) ?? 0;
    final chgRaw = int.tryParse((sys['chg_state'] ?? '-1').toString()) ?? -1;
    final chargingState = switch (chgRaw) {
      0 => BatteryChargingState.charging,
      1 => BatteryChargingState.full,
      2 => BatteryChargingState.discharging,
      3 => BatteryChargingState.noBattery,
      _ => BatteryChargingState.unknown,
    };

    final bars = int.tryParse((sys['SignalStrength'] ?? '0').toString()) ?? 0;
    final netTypeCode =
        int.tryParse((sys['NetworkType'] ?? '0').toString()) ?? 0;
    final operatorName = (sys['NetworkName'] ?? '').toString().trim();
    final clientsCount =
        int.tryParse((sys['TotalConnNum'] ?? '0').toString()) ?? 0;
    final model = (sys['DeviceName'] ?? 'Alcatel LinkZone').toString().trim();

    // Best-effort usage stats
    var rx = 0;
    var tx = 0;
    try {
      final usage = await _rpc(
        dio,
        gatewayIp,
        method: 'GetUsageRecord',
        token: token,
      );
      if (usage != null) {
        rx = int.tryParse((usage['CurrUseData'] ?? usage['HUseData'] ?? '0')
                .toString()) ??
            0;
        tx = int.tryParse((usage['CurrUploadData'] ?? '0').toString()) ?? 0;
      }
    } catch (_) {}

    return MiFiStatus(
      battery: BatteryInfo(
        percentage: batCap.clamp(0, 100),
        chargingState: chargingState,
      ),
      signal: SignalInfo(
        bars: bars.clamp(0, 5),
        networkGeneration: _parseAlcatelNetworkType(netTypeCode),
        operatorName: operatorName.isEmpty ? null : operatorName,
        detectedCarrier:
            CarrierType.detectFromOperator(operatorName: operatorName),
      ),
      connectedClientsCount: clientsCount,
      sessionDownloadBytes: rx,
      sessionUploadBytes: tx,
      gatewayIp: gatewayIp,
      deviceModel: model,
      fetchedAt: DateTime.now(),
    );
  }

  Future<Map<String, dynamic>?> _rpc(
    Dio dio,
    String gatewayIp, {
    required String method,
    Map<String, dynamic>? params,
    String? token,
  }) async {
    final payload = jsonEncode({
      'jsonrpc': '2.0',
      'method': method,
      'params': params ?? const <String, dynamic>{},
      'id': '1',
    });

    final res = await dio.post<String>(
      'http://$gatewayIp$_apiPath',
      data: payload,
      options: Options(
        headers: {
          'Referer': 'http://$gatewayIp/index.html',
          'Origin': 'http://$gatewayIp',
          'Content-Type': 'application/json; charset=UTF-8',
          '_TclRequestVerificationKey': _defaultVerificationKey,
          if (token != null && token.isNotEmpty)
            '_TclRequestVerificationToken': token,
        },
      ),
    );

    if (res.statusCode != 200 || res.data == null) return null;
    final decoded = jsonDecode(res.data!);
    if (decoded is! Map) return null;
    if (decoded['error'] != null) return null;
    final result = decoded['result'];
    if (result is Map<String, dynamic>) return result;
    if (result is Map) return Map<String, dynamic>.from(result);
    return null;
  }

  static NetworkGeneration _parseAlcatelNetworkType(int code) {
    if (code == 0) return NetworkGeneration.noService;
    if (code >= 1 && code <= 2) return NetworkGeneration.twoG;
    if (code >= 3 && code <= 7) return NetworkGeneration.threeG;
    if (code == 8) return NetworkGeneration.fourG;
    if (code == 9) return NetworkGeneration.fourGPlus;
    if (code >= 10) return NetworkGeneration.fiveG;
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
