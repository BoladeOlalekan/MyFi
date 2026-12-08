import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mymifi/core/constants/carrier_constants.dart';
import 'package:mymifi/core/network/gateway_detector.dart';
import 'package:mymifi/core/security/secure_credential_store.dart';
import 'package:mymifi/data/drivers/driver_detector.dart';
import 'package:mymifi/data/drivers/mifi_driver.dart';
import 'package:mymifi/data/repositories/balance_history_repository.dart';
import 'package:mymifi/data/repositories/local_database.dart';
import 'package:mymifi/data/repositories/profile_repository.dart';
import 'package:mymifi/domain/entities/alert_settings.dart';
import 'package:mymifi/domain/entities/battery_info.dart';
import 'package:mymifi/domain/entities/connected_client.dart';
import 'package:mymifi/domain/entities/data_balance.dart';
import 'package:mymifi/domain/entities/diagnostic_entry.dart';
import 'package:mymifi/domain/entities/mifi_credentials.dart';
import 'package:mymifi/domain/entities/mifi_profile.dart';
import 'package:mymifi/domain/entities/mifi_status.dart';
import 'package:mymifi/domain/entities/signal_info.dart';
import 'package:mymifi/domain/entities/sms_message.dart';
import 'package:mymifi/main.dart';
import 'package:mymifi/presentation/providers/app_providers.dart';
import 'package:mymifi/services/permission_service.dart';

// -----------------------------------------------------------------------------
// Deterministic Test Fakes (no platform channels required)
// -----------------------------------------------------------------------------

class _MemoryProfileRepo extends ProfileRepository {
  _MemoryProfileRepo({List<MiFiProfile>? initial})
      : _profiles = List<MiFiProfile>.from(initial ?? []),
        super(localDatabase: LocalDatabase());

  final List<MiFiProfile> _profiles;
  String? _activeId;
  AppPreferences _prefs = const AppPreferences();

  @override
  Future<List<MiFiProfile>> getAllProfiles() async => List.of(_profiles);

  @override
  Future<void> saveProfile(MiFiProfile profile) async {
    _profiles.removeWhere((p) => p.id == profile.id);
    _profiles.add(profile);
  }

  @override
  Future<void> deleteProfile(String profileId) async {
    _profiles.removeWhere((p) => p.id == profileId);
  }

  @override
  Future<String?> getActiveProfileId() async => _activeId;

  @override
  Future<void> setActiveProfileId(String? profileId) async {
    _activeId = profileId;
  }

  @override
  Future<AppPreferences> loadPreferences() async => _prefs;

  @override
  Future<void> savePreferences(AppPreferences settings) async {
    _prefs = settings;
  }
}

class _MemoryBalanceRepo extends BalanceHistoryRepository {
  _MemoryBalanceRepo() : super(localDatabase: LocalDatabase());

  final List<DataBalance> _balances = [];
  final List<DiagnosticEntry> _logs = [];

  @override
  Future<DataBalance> insertBalance(DataBalance balance) async {
    final saved = balance.copyWith(id: _balances.length + 1);
    _balances.insert(0, saved);
    return saved;
  }

  @override
  Future<DataBalance?> getLatestBalance(String profileId) async {
    return _balances.where((b) => b.profileId == profileId).firstOrNull;
  }

  @override
  Future<List<DataBalance>> getHistory(
    String profileId, {
    int limit = 25,
  }) async {
    return _balances
        .where((b) => b.profileId == profileId)
        .take(limit)
        .toList();
  }

  @override
  Future<void> addDiagnosticLog(DiagnosticEntry entry) async {
    _logs.insert(0, entry);
  }

  @override
  Future<List<DiagnosticEntry>> getDiagnosticLogs({int limit = 80}) async {
    return _logs.take(limit).toList();
  }

  @override
  Future<void> clearDiagnosticLogs() async => _logs.clear();
}

class _MemoryCredStore implements CredentialStore {
  final Map<String, MiFiCredentials> _creds = {};

  @override
  Future<void> deleteCredentials(String profileId) async =>
      _creds.remove(profileId);

  @override
  Future<bool> hasCredentials(String profileId) async =>
      _creds.containsKey(profileId);

  @override
  Future<MiFiCredentials?> readCredentials(String profileId) async =>
      _creds[profileId];

  @override
  Future<void> saveCredentials(
    String profileId,
    MiFiCredentials credentials,
  ) async {
    _creds[profileId] = credentials;
  }
}

class _StubGatewayDetector extends GatewayDetector {
  @override
  Future<WifiNetworkSnapshot> getCurrentNetwork() async {
    return const WifiNetworkSnapshot(
      isConnectedToWifi: true,
      ssid: 'MTN_4G_MiFi',
      gatewayIp: '192.168.8.1',
      localIp: '192.168.8.101',
    );
  }

  @override
  Stream<WifiNetworkSnapshot> watchWifiChanges() => const Stream.empty();
}

class _StubHuaweiDriver implements MiFiDriver {
  @override
  MiFiDriverType get driverType => MiFiDriverType.huaweiHiLink;

  @override
  Future<bool> probe(String gatewayIp) async => true;

  @override
  Future<MiFiStatus> fetchStatus(
    String gatewayIp, {
    MiFiCredentials? credentials,
  }) async {
    return MiFiStatus(
      battery: const BatteryInfo(
        percentage: 72,
        chargingState: BatteryChargingState.discharging,
        estimatedRuntime: Duration(hours: 5, minutes: 20),
        drainRatePercentPerHour: 12.0,
      ),
      signal: const SignalInfo(
        bars: 4,
        networkGeneration: NetworkGeneration.fourGPlus,
        rsrpDbm: -86,
        operatorName: 'MTN-NG',
        plmnNumeric: '62130',
        detectedCarrier: CarrierType.mtn,
      ),
      connectedClientsCount: 2,
      sessionDownloadBytes: 300 * 1024 * 1024,
      sessionUploadBytes: 40 * 1024 * 1024,
      gatewayIp: gatewayIp,
      deviceModel: 'E5577Cs-321',
      fetchedAt: DateTime.now(),
    );
  }

  @override
  Future<bool> verifyCredentials(String gatewayIp, MiFiCredentials creds) async =>
      true;

  @override
  Future<List<ConnectedClient>> fetchConnectedClients(
    String gatewayIp,
    MiFiCredentials creds,
  ) async =>
      const [
        ConnectedClient(
          macAddress: 'A4:83:E7:21:9B:04',
          hostName: 'Pixel-8-Pro',
          ipAddress: '192.168.8.101',
          connectedDurationSeconds: 1800,
        ),
        ConnectedClient(
          macAddress: 'DC:A6:32:8F:11:C2',
          hostName: 'ThinkPad-X1',
          ipAddress: '192.168.8.102',
          connectedDurationSeconds: 900,
        ),
      ];

  @override
  Future<List<SmsMessage>> fetchRecentSms(
    String gatewayIp,
    MiFiCredentials creds, {
    int count = 20,
  }) async =>
      [
        SmsMessage(
          id: 'sms-1',
          sender: 'MTN',
          body:
              'Your Data Balance: 12.40GB Monthly Plan valid till 19/01/2027. Main Airtime: N1,450.00.',
          receivedAt: DateTime.now().subtract(const Duration(minutes: 5)),
        ),
      ];

  @override
  Future<String> sendUssd(
    String gatewayIp,
    MiFiCredentials creds,
    String ussdCode,
  ) async =>
      'Data Balance: 12.40GB Monthly Plan expires 19/01/2027.';

  @override
  Future<void> sendSms(
    String gatewayIp,
    MiFiCredentials creds,
    String recipient,
    String body,
  ) async {}

  @override
  Future<void> logout(String gatewayIp) async {}

  @override
  Future<String> runDiagnosticProbe(String gatewayIp) async => 'Huawei OK';
}

class _StubPermissionService extends PermissionService {
  _StubPermissionService({required this.autoPrompt});

  final bool autoPrompt;
  bool granted = false;

  @override
  Future<bool> shouldAutoPromptOnLaunch() async => autoPrompt && !granted;

  @override
  Future<AppPermissionsSnapshot> checkAll() async => AppPermissionsSnapshot(
        locationGranted: granted || !autoPrompt,
        notificationGranted: granted || !autoPrompt,
        batteryOptimizationIgnored: granted || !autoPrompt,
      );

  @override
  Future<AppPermissionsSnapshot> requestAll({
    bool includeBatteryOptimization = true,
  }) async {
    granted = true;
    return checkAll();
  }

  @override
  Future<void> markFirstLaunchPromptCompleted() async {}
}

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  Widget buildApp({
    List<MiFiProfile>? initialProfiles,
    bool autoPromptPermissions = false,
    bool seedCredentials = false,
  }) {
    final profileRepo = _MemoryProfileRepo(initial: initialProfiles);
    final balanceRepo = _MemoryBalanceRepo();
    final credStore = _MemoryCredStore();
    if (seedCredentials && initialProfiles != null) {
      for (final p in initialProfiles) {
        credStore.saveCredentials(
          p.id,
          const MiFiCredentials(username: 'admin', password: 'secret'),
        );
      }
    }

    return ProviderScope(
      overrides: [
        profileRepositoryProvider.overrideWithValue(profileRepo),
        balanceHistoryRepositoryProvider.overrideWithValue(balanceRepo),
        credentialStoreProvider.overrideWithValue(credStore),
        gatewayDetectorProvider.overrideWithValue(_StubGatewayDetector()),
        driverDetectorProvider.overrideWithValue(
          DriverDetector(hardwareDrivers: [_StubHuaweiDriver()]),
        ),
        permissionServiceProvider.overrideWithValue(
          _StubPermissionService(autoPrompt: autoPromptPermissions),
        ),
      ],
      child: const MyFiApp(),
    );
  }

  testWidgets(
      'First launch automatically presents modern permission sheet, then discovers real router (no demo mode)',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(buildApp(autoPromptPermissions: true));
    await tester.pump();

    // Branded Splash Screen appears immediately on launch
    expect(find.text('MyFi'), findsOneWidget);
    expect(find.text('Portable router telemetry'), findsOneWidget);

    // Wait for splash reveal timer and transition to Onboarding + permission sheet
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pumpAndSettle();

    // Modern permission primer sheet appears automatically on first launch
    expect(find.text('Allow device access'), findsOneWidget);
    expect(find.text('Location (Wi-Fi Discovery)'), findsOneWidget);
    expect(find.text('Notifications'), findsOneWidget);

    // Grant permissions
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();

    // Back on real Onboarding with NO Demo Simulator
    expect(find.text('Connect your MiFi'), findsOneWidget);
    expect(find.text('Demo Simulator'), findsNothing);
    expect(find.text('Explore in Demo Mode'), findsNothing);

    // Tap Auto-Detect Router -> discovers Huawei router -> Skip Read-Only -> Dashboard
    await tester.tap(find.byKey(const Key('auto_detect_router_button')));
    await tester.pumpAndSettle();
    expect(find.text('Router credentials'), findsOneWidget);

    await tester.tap(find.byKey(const Key('skip_credentials_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('hero_battery_percentage')), findsOneWidget);
    expect(find.text('72%'), findsOneWidget);
  });

  testWidgets('Dashboard renders real telemetry and navigates across all 4 tabs',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final huaweiProfile = MiFiProfile(
      id: 'huawei-mtn',
      name: 'MTN Huawei',
      ssid: 'MTN_4G_MiFi',
      gatewayIp: '192.168.8.1',
      driverType: MiFiDriverType.huaweiHiLink,
      carrier: CarrierType.mtn,
      hasCredentials: true,
      createdAt: DateTime(2026, 12, 7),
    );

    await tester.pumpWidget(
      buildApp(initialProfiles: [huaweiProfile], seedCredentials: true),
    );
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pumpAndSettle();

    expect(find.text('72%'), findsOneWidget);
    expect(find.text('12.40 GB'), findsOneWidget);
    expect(find.text('2 clients'), findsOneWidget);
    expect(find.text('DEMO CONTROLS'), findsNothing);

    // Navigate across tabs
    await tester.tap(find.text('Balances'));
    await tester.pumpAndSettle();
    expect(find.text('Refresh Balance'), findsOneWidget);

    await tester.tap(find.text('Devices'));
    await tester.pumpAndSettle();
    expect(find.text('Pixel-8-Pro'), findsOneWidget);
    expect(find.text('ThinkPad-X1'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('SMART THRESHOLD ALERTS'), findsOneWidget);
    expect(find.text('Firmware Diagnostics Console'), findsOneWidget);
    // Default theme on fresh install follows system
    expect(find.text('System'), findsOneWidget);

    // Low Data Threshold dropdown opens and renders all double options cleanly
    final lowDataSelect = find.byKey(const Key('low_data_threshold_select'));
    await tester.ensureVisible(lowDataSelect);
    await tester.pumpAndSettle();
    await tester.tap(lowDataSelect);
    await tester.pumpAndSettle();
    expect(find.text('250 MB'), findsOneWidget);
    expect(find.text('1 GB'), findsOneWidget);
    expect(find.text('2 GB'), findsOneWidget);

    await tester.tap(find.text('1 GB'));
    await tester.pumpAndSettle();
    expect(find.text('Notify below 1 GB'), findsOneWidget);
  });
}
