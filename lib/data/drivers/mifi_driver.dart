import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';

import '../../core/constants/network_constants.dart';
import '../../core/network/local_only_http_interceptor.dart';
import '../../core/network/router_wakeup_interceptor.dart';
import '../../domain/entities/connected_client.dart';
import '../../domain/entities/mifi_credentials.dart';
import '../../domain/entities/mifi_profile.dart';
import '../../domain/entities/mifi_status.dart';
import '../../domain/entities/sms_message.dart';

/// Abstract hardware adapter interface for portable MiFi routers (Section 5.1).
///
/// Adding a new MiFi vendor requires implementing this interface and registering
/// the driver in [DriverDetector]—zero changes to UI or background services (NFR-05).
abstract class MiFiDriver {
  MiFiDriverType get driverType;

  /// Lightweight unauthenticated check confirming this driver supports the gateway.
  Future<bool> probe(String gatewayIp);

  /// Fetches battery, signal, operator, connected client count, and session traffic.
  ///
  /// Must work unauthenticated wherever the firmware allows; only uses [credentials]
  /// via an ephemeral login->fetch->logout cycle when the router requires auth.
  Future<MiFiStatus> fetchStatus(
    String gatewayIp, {
    MiFiCredentials? credentials,
  });

  /// Validates admin credentials via an ephemeral login -> logout handshake (FR-02).
  Future<bool> verifyCredentials(String gatewayIp, MiFiCredentials creds);

  /// Fetches connected Wi-Fi clients (ephemeral login -> fetch -> logout).
  Future<List<ConnectedClient>> fetchConnectedClients(
    String gatewayIp,
    MiFiCredentials creds,
  );

  /// Fetches recent SMS inbox messages (ephemeral login -> fetch -> logout).
  Future<List<SmsMessage>> fetchRecentSms(
    String gatewayIp,
    MiFiCredentials creds, {
    int count = 20,
  });

  /// Sends a carrier USSD code via the router and returns the carrier reply text.
  Future<String> sendUssd(
    String gatewayIp,
    MiFiCredentials creds,
    String ussdCode,
  );

  /// Sends an SMS message through the MiFi's SIM (used for carrier SMS fallback).
  Future<void> sendSms(
    String gatewayIp,
    MiFiCredentials creds,
    String recipient,
    String body,
  );

  /// Explicitly terminates any active router admin session.
  Future<void> logout(String gatewayIp);

  /// Executes a safe, redacted diagnostic probe for firmware debugging (FR-10).
  Future<String> runDiagnosticProbe(String gatewayIp);
}

/// Shared factory that builds hardened local-LAN-only [Dio] instances.
class MiFiHttpClientFactory {
  const MiFiHttpClientFactory._();

  static ({Dio dio, CookieJar cookieJar}) create({
    HttpClientAdapter? adapter,
    bool allowLoopbackForTests = false,
    bool? enableWakeUpRetry,
    Duration? wakeUpRetryDelay,
  }) {
    final cookieJar = CookieJar();
    final dio = Dio(
      BaseOptions(
        connectTimeout: NetworkConstants.connectTimeout,
        receiveTimeout: NetworkConstants.receiveTimeout,
        sendTimeout: NetworkConstants.sendTimeout,
        responseType: ResponseType.plain,
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    if (adapter != null) {
      dio.httpClientAdapter = adapter;
    } else {
      dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () {
          final httpClient = HttpClient();
          // Always connect directly to local LAN router (bypass any HTTP proxy)
          httpClient.findProxy = (_) => 'DIRECT';
          // Permit self-signed HTTPS certs STRICTLY for RFC1918 private LAN gateways
          // (needed by modern ZLT/Huawei/ZTE routers that serve admin UI over https://192.168.x.x)
          httpClient.badCertificateCallback = (cert, host, port) =>
              NetworkConstants.isAllowedLocalHost(
                host,
                allowLoopback: allowLoopbackForTests,
              );
          return httpClient;
        },
      );
    }
    // Security interceptor MUST run before any other interceptor.
    dio.interceptors.add(
      LocalOnlyHttpInterceptor(allowLoopbackForTests: allowLoopbackForTests),
    );
    // Shared wake-up & HTTPS-fallback resilience for all 7 drivers on real LANs
    // (disabled by default when a mock adapter is injected so unit tests stay fast).
    if (enableWakeUpRetry ?? (adapter == null)) {
      dio.interceptors.add(
        RouterWakeUpInterceptor(
          dio: dio,
          retryDelay: wakeUpRetryDelay,
          allowLoopbackForTests: allowLoopbackForTests,
        ),
      );
    }
    dio.interceptors.add(CookieManager(cookieJar));
    return (dio: dio, cookieJar: cookieJar);
  }
}
