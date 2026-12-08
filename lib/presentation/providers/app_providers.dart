import 'dart:async';
import 'dart:convert';
import 'dart:ui' show AppLifecycleState;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/carrier_constants.dart';
import '../../core/constants/network_constants.dart';
import '../../core/errors/mifi_exceptions.dart';
import '../../core/network/gateway_detector.dart';
import '../../core/security/secure_credential_store.dart';
import '../../core/utils/debug_logger.dart';
import '../../core/utils/formatters.dart';
import '../../data/carriers/carrier_parser.dart';
import '../../data/drivers/driver_detector.dart';
import '../../data/drivers/mifi_driver.dart';
import '../../data/repositories/balance_history_repository.dart';
import '../../data/repositories/local_database.dart';
import '../../data/repositories/mifi_repository.dart';
import '../../data/repositories/profile_repository.dart';
import '../../domain/entities/alert_settings.dart';
import '../../domain/entities/connected_client.dart';
import '../../domain/entities/data_balance.dart';
import '../../domain/entities/diagnostic_entry.dart';
import '../../domain/entities/mifi_credentials.dart';
import '../../domain/entities/mifi_profile.dart';
import '../../domain/entities/mifi_status.dart';
import '../../domain/entities/sms_message.dart';
import '../../domain/usecases/auto_detect_mifi.dart';
import '../../domain/usecases/poll_mifi_status.dart';
import '../../domain/usecases/refresh_carrier_balance.dart';
import '../../services/foreground_monitor_service.dart';
import '../../services/notification_service.dart';
import '../../services/permission_service.dart';

// -----------------------------------------------------------------------------
// Infrastructure & Dependency Injection Providers
// -----------------------------------------------------------------------------

final localDatabaseProvider = Provider<LocalDatabase>((ref) {
  final db = LocalDatabase();
  ref.onDispose(db.close);
  return db;
});

final credentialStoreProvider = Provider<CredentialStore>((ref) {
  return SecureCredentialStore();
});

final gatewayDetectorProvider = Provider<GatewayDetector>((ref) {
  return GatewayDetector();
});

final driverDetectorProvider = Provider<DriverDetector>((ref) {
  return DriverDetector();
});

final carrierParserRegistryProvider = Provider<CarrierParserRegistry>((ref) {
  return CarrierParserRegistry();
});

final profileRepositoryProvider = Provider<ProfileRepository>((ref) {
  return ProfileRepository(localDatabase: ref.watch(localDatabaseProvider));
});

final balanceHistoryRepositoryProvider =
    Provider<BalanceHistoryRepository>((ref) {
  return BalanceHistoryRepository(
    localDatabase: ref.watch(localDatabaseProvider),
  );
});

final mifiRepositoryProvider = Provider<MiFiRepository>((ref) {
  return MiFiRepository(
    driverDetector: ref.watch(driverDetectorProvider),
    credentialStore: ref.watch(credentialStoreProvider),
  );
});

final pollMiFiStatusProvider = Provider<PollMiFiStatus>((ref) {
  return PollMiFiStatus(ref.watch(mifiRepositoryProvider));
});

final refreshCarrierBalanceProvider = Provider<RefreshCarrierBalance>((ref) {
  return RefreshCarrierBalance(
    mifiRepository: ref.watch(mifiRepositoryProvider),
    parserRegistry: ref.watch(carrierParserRegistryProvider),
    historyRepository: ref.watch(balanceHistoryRepositoryProvider),
  );
});

final autoDetectMiFiProvider = Provider<AutoDetectMiFi>((ref) {
  return AutoDetectMiFi(
    gatewayDetector: ref.watch(gatewayDetectorProvider),
    driverDetector: ref.watch(driverDetectorProvider),
  );
});

final notificationServiceProvider = Provider<NotificationService>((ref) {
  return NotificationService();
});

final foregroundMonitorServiceProvider =
    Provider<ForegroundMonitorService>((ref) {
  return ForegroundMonitorService();
});

final permissionServiceProvider = Provider<PermissionService>((ref) {
  return PermissionService();
});

// -----------------------------------------------------------------------------
// App Preferences Provider
// -----------------------------------------------------------------------------

class AppPreferencesNotifier extends Notifier<AppPreferences> {
  @override
  AppPreferences build() {
    unawaited(_load());
    return const AppPreferences();
  }

  Future<void> _load() async {
    try {
      final loaded = await ref.read(profileRepositoryProvider).loadPreferences();
      state = loaded;
    } catch (_) {}
  }

  Future<void> update(AppPreferences next) async {
    state = next;
    try {
      await ref.read(profileRepositoryProvider).savePreferences(next);
    } catch (_) {}
    // Sync foreground service settings if active
    final controller = ref.read(mifiControllerProvider.notifier);
    await controller.syncBackgroundService();
  }
}

final appPreferencesProvider =
    NotifierProvider<AppPreferencesNotifier, AppPreferences>(
  AppPreferencesNotifier.new,
);

// -----------------------------------------------------------------------------
// Main MiFi Application State & Controller
// -----------------------------------------------------------------------------

class MiFiAppState {
  const MiFiAppState({
    this.isInitialized = false,
    this.profiles = const [],
    this.activeProfile,
    this.currentWifi,
    this.status,
    this.latestBalance,
    this.balanceHistory = const [],
    this.carrierSms = const [],
    this.connectedClients = const [],
    this.diagnosticLogs = const [],
    this.isPolling = false,
    this.isRefreshingBalance = false,
    this.isLoadingClients = false,
    this.isOffNetwork = false,
    this.errorMessage,
    this.balanceErrorMessage,
    this.lastProbeOutput,
  });

  final bool isInitialized;
  final List<MiFiProfile> profiles;
  final MiFiProfile? activeProfile;
  final WifiNetworkSnapshot? currentWifi;
  final MiFiStatus? status;
  final DataBalance? latestBalance;
  final List<DataBalance> balanceHistory;
  final List<SmsMessage> carrierSms;
  final List<ConnectedClient> connectedClients;
  final List<DiagnosticEntry> diagnosticLogs;
  final bool isPolling;
  final bool isRefreshingBalance;
  final bool isLoadingClients;
  final bool isOffNetwork;
  final String? errorMessage;
  final String? balanceErrorMessage;
  final String? lastProbeOutput;

  bool get hasProfiles => profiles.isNotEmpty;

  CarrierType get effectiveCarrier {
    final profile = activeProfile;
    if (profile == null) return CarrierType.unknown;
    if (profile.carrierManualOverride && profile.carrier != CarrierType.unknown) {
      return profile.carrier;
    }
    final liveCarrier = status?.signal.detectedCarrier;
    if (liveCarrier != null && liveCarrier != CarrierType.unknown) {
      return liveCarrier;
    }
    return profile.carrier;
  }

  MiFiAppState copyWith({
    bool? isInitialized,
    List<MiFiProfile>? profiles,
    MiFiProfile? activeProfile,
    bool clearActiveProfile = false,
    WifiNetworkSnapshot? currentWifi,
    MiFiStatus? status,
    bool clearStatus = false,
    DataBalance? latestBalance,
    bool clearBalance = false,
    List<DataBalance>? balanceHistory,
    List<SmsMessage>? carrierSms,
    List<ConnectedClient>? connectedClients,
    List<DiagnosticEntry>? diagnosticLogs,
    bool? isPolling,
    bool? isRefreshingBalance,
    bool? isLoadingClients,
    bool? isOffNetwork,
    String? errorMessage,
    bool clearError = false,
    String? balanceErrorMessage,
    bool clearBalanceError = false,
    String? lastProbeOutput,
  }) {
    return MiFiAppState(
      isInitialized: isInitialized ?? this.isInitialized,
      profiles: profiles ?? this.profiles,
      activeProfile:
          clearActiveProfile ? null : (activeProfile ?? this.activeProfile),
      currentWifi: currentWifi ?? this.currentWifi,
      status: clearStatus ? null : (status ?? this.status),
      latestBalance:
          clearBalance ? null : (latestBalance ?? this.latestBalance),
      balanceHistory: balanceHistory ?? this.balanceHistory,
      carrierSms: carrierSms ?? this.carrierSms,
      connectedClients: connectedClients ?? this.connectedClients,
      diagnosticLogs: diagnosticLogs ?? this.diagnosticLogs,
      isPolling: isPolling ?? this.isPolling,
      isRefreshingBalance: isRefreshingBalance ?? this.isRefreshingBalance,
      isLoadingClients: isLoadingClients ?? this.isLoadingClients,
      isOffNetwork: isOffNetwork ?? this.isOffNetwork,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      balanceErrorMessage: clearBalanceError
          ? null
          : (balanceErrorMessage ?? this.balanceErrorMessage),
      lastProbeOutput: lastProbeOutput ?? this.lastProbeOutput,
    );
  }
}

class MiFiController extends Notifier<MiFiAppState> {
  StreamSubscription<WifiNetworkSnapshot>? _wifiSub;
  Timer? _foregroundTimer;
  bool _isPollInFlight = false;
  bool _isAppInForeground = true;

  @override
  MiFiAppState build() {
    final fgService = ref.read(foregroundMonitorServiceProvider);
    ref.onDispose(() {
      _wifiSub?.cancel();
      _foregroundTimer?.cancel();
      fgService.detachListener();
    });
    unawaited(_bootstrap());
    return const MiFiAppState();
  }

  Future<void> _bootstrap() async {
    try {
      await ref.read(notificationServiceProvider).initialize();

      final profileRepo = ref.read(profileRepositoryProvider);
      final historyRepo = ref.read(balanceHistoryRepositoryProvider);
      final gatewayDetector = ref.read(gatewayDetectorProvider);

      final profiles = await profileRepo.getAllProfiles();
      final activeId = await profileRepo.getActiveProfileId();
      final wifi = await gatewayDetector.getCurrentNetwork();
      final diagLogs = await historyRepo.getDiagnosticLogs();

      MiFiProfile? active;
      if (wifi.isConnectedToWifi && wifi.ssid != null) {
        active = profiles
            .where((p) => p.ssid.toLowerCase() == wifi.ssid!.toLowerCase())
            .firstOrNull;
      }
      active ??= profiles.where((p) => p.id == activeId).firstOrNull;
      active ??= profiles.firstOrNull;

      DataBalance? cachedBalance;
      List<DataBalance> history = const [];
      if (active != null) {
        cachedBalance = await historyRepo.getLatestBalance(active.id);
        history = await historyRepo.getHistory(active.id);
      }

      state = state.copyWith(
        isInitialized: true,
        profiles: profiles,
        activeProfile: active,
        currentWifi: wifi,
        latestBalance: cachedBalance,
        balanceHistory: history,
        diagnosticLogs: diagLogs,
      );

      _startWifiWatcher();
      _attachForegroundServiceListener();

      if (active != null) {
        await pollNow();
        await syncBalance(activeRefresh: false);
        await refreshClients();
        await syncBackgroundService();
        _startForegroundUiTimer();
      }
    } catch (e) {
      state = state.copyWith(
        isInitialized: true,
        errorMessage: 'Initialization warning: ${e.toString()}',
      );
    }
  }

  void _startWifiWatcher() {
    _wifiSub?.cancel();
    _wifiSub = ref.read(gatewayDetectorProvider).watchWifiChanges().listen(
      (snapshot) async {
        state = state.copyWith(currentWifi: snapshot);
        final active = state.activeProfile;
        if (active == null) return;

        // FR-08: Auto-switch saved profile when Android joins another saved MiFi SSID
        if (snapshot.isConnectedToWifi && snapshot.ssid != null) {
          final matched = state.profiles
              .where(
                (p) => p.ssid.toLowerCase() == snapshot.ssid!.toLowerCase(),
              )
              .firstOrNull;
          if (matched != null && matched.id != active.id) {
            await switchProfile(matched.id);
            return;
          }
        }

        // FR-09: Auto-pause polling & stop foreground service off-network
        final onSavedMiFi = snapshot.isConnectedToWifi &&
            (snapshot.ssid == null ||
                active.ssid.isEmpty ||
                snapshot.ssid!.toLowerCase() == active.ssid.toLowerCase());

        if (!onSavedMiFi) {
          state = state.copyWith(isOffNetwork: true);
          await ref.read(foregroundMonitorServiceProvider).stop();
        } else {
          state = state.copyWith(isOffNetwork: false);
          await pollNow();
          await syncBackgroundService();
        }
      },
    );
  }

  void _attachForegroundServiceListener() {
    final fg = ref.read(foregroundMonitorServiceProvider);
    final prefs = ref.read(appPreferencesProvider);
    fg.initialize(pollingIntervalSeconds: prefs.pollingIntervalSeconds);
    fg.attachListener((data) {
      if (data is! Map) return;
      final type = data['type'] as String?;
      if (type == 'status_update' && data['status'] is Map) {
        final parsed = MiFiStatus.fromJson(
          Map<String, dynamic>.from(data['status'] as Map),
        );
        state = state.copyWith(
          status: parsed,
          isOffNetwork: false,
          clearError: true,
        );
        final profile = state.activeProfile;
        if (profile != null) {
          unawaited(
            ref.read(notificationServiceProvider).processStatusAlerts(
                  profile: profile,
                  status: parsed,
                  preferences: ref.read(appPreferencesProvider),
                ),
          );
        }
      } else if (type == 'off_network') {
        state = state.copyWith(isOffNetwork: true);
      } else if (type == 'manual_refresh_requested') {
        unawaited(pollNow());
      }
    });
  }

  void _startForegroundUiTimer() {
    _foregroundTimer?.cancel();
    if (!_isAppInForeground) return;
    _foregroundTimer = Timer.periodic(
      NetworkConstants.foregroundLivePollInterval,
      (_) {
        if (_isAppInForeground &&
            state.activeProfile != null &&
            !state.isOffNetwork) {
          unawaited(pollNow(silent: true));
        }
      },
    );
  }

  /// Pauses fast live UI polling when the app moves to background, and resumes
  /// immediately with a live refresh when the user returns to the app.
  void onAppLifecycleChanged(AppLifecycleState lifecycle) {
    final inForeground = lifecycle == AppLifecycleState.resumed;
    if (inForeground == _isAppInForeground) return;
    _isAppInForeground = inForeground;
    MyFiLog.d('App', 'Lifecycle -> ${lifecycle.name} (foreground=$inForeground)');
    if (inForeground) {
      if (state.activeProfile != null && !state.isOffNetwork) {
        unawaited(pollNow(silent: true));
        _startForegroundUiTimer();
      }
    } else {
      _foregroundTimer?.cancel();
      _foregroundTimer = null;
    }
  }

  /// Saves a discovered or manual profile (plus optional verified credentials) and activates it.
  Future<void> saveAndActivateProfile(
    MiFiProfile profile, {
    MiFiCredentials? credentials,
  }) async {
    var updated = profile;
    if (credentials != null && !credentials.isEmpty) {
      await ref.read(credentialStoreProvider).saveCredentials(
            profile.id,
            credentials,
          );
      updated = profile.copyWith(
        username: credentials.username,
        hasCredentials: true,
      );
    }

    final repo = ref.read(profileRepositoryProvider);
    await repo.saveProfile(updated);
    await repo.setActiveProfileId(updated.id);

    final all = await repo.getAllProfiles();
    final history = await ref
        .read(balanceHistoryRepositoryProvider)
        .getHistory(updated.id);

    state = state.copyWith(
      profiles: all,
      activeProfile: updated,
      isOffNetwork: false,
      clearStatus: true,
      latestBalance: history.firstOrNull,
      balanceHistory: history,
      carrierSms: const [],
      connectedClients: const [],
      clearError: true,
      clearBalanceError: true,
    );

    await _logDiagnostic(
      'profile',
      'Activated profile "${updated.name}" (${updated.driverType.displayName} @ ${updated.gatewayIp})',
      severity: DiagnosticSeverity.success,
    );

    await pollNow();
    if (updated.hasCredentials) {
      await syncBalance(activeRefresh: false);
      await refreshClients();
    }
    await syncBackgroundService();
    _startForegroundUiTimer();
  }

  /// Switches active profile between multiple saved MiFi devices (FR-08).
  Future<void> switchProfile(String profileId) async {
    final target =
        state.profiles.where((p) => p.id == profileId).firstOrNull;
    if (target == null) return;

    await ref.read(profileRepositoryProvider).setActiveProfileId(target.id);

    final historyRepo = ref.read(balanceHistoryRepositoryProvider);
    final latest = await historyRepo.getLatestBalance(target.id);
    final history = await historyRepo.getHistory(target.id);

    state = state.copyWith(
      activeProfile: target,
      clearStatus: true,
      latestBalance: latest,
      balanceHistory: history,
      carrierSms: const [],
      connectedClients: const [],
      isOffNetwork: false,
      clearError: true,
      clearBalanceError: true,
    );

    await pollNow();
    if (target.hasCredentials) {
      await syncBalance(activeRefresh: false);
      await refreshClients();
    }
    await syncBackgroundService();
  }

  Future<void> updateActiveProfile(MiFiProfile updated) async {
    await ref.read(profileRepositoryProvider).saveProfile(updated);
    final all = await ref.read(profileRepositoryProvider).getAllProfiles();
    state = state.copyWith(
      profiles: all,
      activeProfile: updated,
    );
    await syncBackgroundService();
  }

  Future<void> deleteProfile(String profileId) async {
    await ref.read(credentialStoreProvider).deleteCredentials(profileId);
    await ref.read(profileRepositoryProvider).deleteProfile(profileId);
    final remaining = await ref.read(profileRepositoryProvider).getAllProfiles();
    final nextActive = remaining.firstOrNull;
    await ref.read(profileRepositoryProvider).setActiveProfileId(nextActive?.id);

    if (nextActive == null) {
      await ref.read(foregroundMonitorServiceProvider).stop();
      state = state.copyWith(
        profiles: const [],
        clearActiveProfile: true,
        clearStatus: true,
        clearBalance: true,
        balanceHistory: const [],
        carrierSms: const [],
        connectedClients: const [],
      );
    } else {
      state = state.copyWith(profiles: remaining);
      await switchProfile(nextActive.id);
    }
  }

  /// Polls live battery, signal, network mode, traffic, and connected count.
  ///
  /// When [silent] is true (used by the 5s foreground live timer), telemetry
  /// updates smoothly in place without toggling loading spinners or disabling buttons.
  Future<void> pollNow({bool silent = false}) async {
    final profile = state.activeProfile;
    if (profile == null || _isPollInFlight) return;
    _isPollInFlight = true;

    final previous = state.status;
    if (!silent) {
      state = state.copyWith(isPolling: true, clearError: true);
    }
    try {
      final status = await ref.read(pollMiFiStatusProvider).call(profile);

      // Persist auto-detected carrier & device model if not manually overridden
      var effectiveProfile = profile;
      final detectedCarrier = status.signal.detectedCarrier;
      if (!profile.carrierManualOverride &&
          detectedCarrier != CarrierType.unknown &&
          detectedCarrier != profile.carrier) {
        effectiveProfile = profile.copyWith(
          carrier: detectedCarrier,
          deviceModel: status.deviceModel ?? profile.deviceModel,
          lastConnectedAt: DateTime.now(),
        );
        await ref.read(profileRepositoryProvider).saveProfile(effectiveProfile);
      }

      final changed = previous == null ||
          previous.battery.percentage != status.battery.percentage ||
          previous.battery.chargingState != status.battery.chargingState ||
          previous.battery.estimatedRuntime != status.battery.estimatedRuntime ||
          previous.signal.bars != status.signal.bars ||
          previous.signal.networkGeneration != status.signal.networkGeneration ||
          previous.connectedClientsCount != status.connectedClientsCount;

      if (!silent || changed) {
        MyFiLog.d(
          'Poll',
          '${silent ? "[live]" : "[manual]"} batt=${status.battery.percentage}% (${status.battery.chargingState.label}) sig=${status.signal.bars}/5 ${status.signal.networkGeneration.badgeLabel} clients=${status.connectedClientsCount} drain=${status.battery.drainRatePercentPerHour ?? "measuring"}',
        );
      }

      state = state.copyWith(
        activeProfile: effectiveProfile,
        status: status,
        isPolling: false,
        isOffNetwork: false,
        clearError: true,
      );

      await ref.read(notificationServiceProvider).processStatusAlerts(
            profile: effectiveProfile,
            status: status,
            preferences: ref.read(appPreferencesProvider),
          );

      await ref.read(foregroundMonitorServiceProvider).syncNotificationSnapshot(
            profile: effectiveProfile,
            status: status,
            balance: state.latestBalance,
          );
    } on MiFiException catch (e) {
      MyFiLog.d('Poll', 'Error (${silent ? "live" : "manual"}): ${e.userMessage} (${e.technicalDetail})');
      state = state.copyWith(
        isPolling: false,
        errorMessage: e.userMessage,
      );
      if (!silent) {
        await _logDiagnostic(
          'poll',
          e.userMessage,
          payload: e.technicalDetail,
          severity: DiagnosticSeverity.error,
        );
      }
    } catch (e) {
      MyFiLog.d('Poll', 'Unexpected error (${silent ? "live" : "manual"}): $e');
      state = state.copyWith(
        isPolling: false,
        errorMessage: 'Unable to reach MiFi router.',
      );
      if (!silent) {
        await _logDiagnostic(
          'poll',
          'Unexpected poll failure',
          payload: e.toString(),
          severity: DiagnosticSeverity.error,
        );
      }
    } finally {
      _isPollInFlight = false;
    }
  }

  /// Synchronizes Nigerian carrier balance (passive SMS scrape or active USSD + SMS fallback).
  Future<({bool ok, String message})> syncBalance({
    required bool activeRefresh,
  }) async {
    final profile = state.activeProfile;
    if (profile == null) return (ok: false, message: 'No active MiFi profile.');

    state = state.copyWith(isRefreshingBalance: true, clearBalanceError: true);
    MyFiLog.d(
      'Balance',
      'syncBalance(activeRefresh=$activeRefresh) carrier=${state.effectiveCarrier.displayName}',
    );
    try {
      final useCase = ref.read(refreshCarrierBalanceProvider);
      final carrier = state.effectiveCarrier;

      final result = activeRefresh
          ? await useCase.refreshActive(profile, resolvedCarrier: carrier)
          : await useCase.syncPassive(profile, resolvedCarrier: carrier);

      final history = await ref
          .read(balanceHistoryRepositoryProvider)
          .getHistory(profile.id);

      state = state.copyWith(
        isRefreshingBalance: false,
        latestBalance: result.balance ?? state.latestBalance,
        balanceHistory: history,
        carrierSms: result.carrierSms,
        clearBalanceError: true,
      );

      if (result.balance != null) {
        await ref.read(notificationServiceProvider).processBalanceAlert(
              profile: profile,
              balance: result.balance!,
              preferences: ref.read(appPreferencesProvider),
            );
        if (state.status != null) {
          await ref
              .read(foregroundMonitorServiceProvider)
              .syncNotificationSnapshot(
                profile: profile,
                status: state.status!,
                balance: result.balance,
              );
        }
      }

      final msg = result.balance == null
          ? 'No carrier balance SMS found yet.'
          : result.balance!.isUnparsed
              ? 'Carrier replied (raw message saved).'
              : result.usedSmsFallback
                  ? 'Balance updated via SMS fallback.'
                  : activeRefresh
                      ? 'Balance updated via USSD.'
                      : 'Balance synced from MiFi SMS inbox.';

      await _logDiagnostic(
        'balance',
        msg,
        severity: DiagnosticSeverity.success,
      );

      return (ok: true, message: msg);
    } on MiFiException catch (e) {
      state = state.copyWith(
        isRefreshingBalance: false,
        balanceErrorMessage: e.userMessage,
      );
      await _logDiagnostic(
        'balance',
        e.userMessage,
        payload: e.technicalDetail,
        severity: DiagnosticSeverity.warning,
      );
      return (ok: false, message: e.userMessage);
    } catch (e) {
      const fallbackMsg = 'Could not sync carrier balance.';
      state = state.copyWith(
        isRefreshingBalance: false,
        balanceErrorMessage: fallbackMsg,
      );
      await _logDiagnostic(
        'balance',
        fallbackMsg,
        payload: e.toString(),
        severity: DiagnosticSeverity.error,
      );
      return (ok: false, message: fallbackMsg);
    }
  }

  /// Fetches connected Wi-Fi devices (FR-07).
  Future<void> refreshClients() async {
    final profile = state.activeProfile;
    if (profile == null) return;
    if (!profile.hasCredentials) return;

    state = state.copyWith(isLoadingClients: true);
    try {
      final clients =
          await ref.read(mifiRepositoryProvider).fetchConnectedClients(profile);
      MyFiLog.d('Clients', 'Loaded ${clients.length} connected device(s)');
      state = state.copyWith(
        isLoadingClients: false,
        connectedClients: clients,
      );
    } on MiFiException catch (e) {
      MyFiLog.d('Clients', 'Failed: ${e.userMessage} (${e.technicalDetail})');
      state = state.copyWith(isLoadingClients: false);
      await _logDiagnostic(
        'clients',
        e.userMessage,
        payload: e.technicalDetail,
        severity: DiagnosticSeverity.warning,
      );
    } catch (_) {
      state = state.copyWith(isLoadingClients: false);
    }
  }

  /// Validates and saves new admin credentials for the active profile (FR-02).
  Future<({bool ok, String message})> saveCredentialsForActive(
    MiFiCredentials creds,
  ) async {
    final profile = state.activeProfile;
    if (profile == null) return (ok: false, message: 'No active profile.');

    try {
      final valid = await ref
          .read(mifiRepositoryProvider)
          .verifyAndSaveCredentials(profile, creds);
      if (!valid) {
        return (ok: false, message: 'Router rejected username or password.');
      }
      final updated = profile.copyWith(
        username: creds.username,
        hasCredentials: true,
      );
      await updateActiveProfile(updated);
      await refreshClients();
      await syncBalance(activeRefresh: false);
      return (ok: true, message: 'Credentials verified and encrypted.');
    } on MiFiException catch (e) {
      return (ok: false, message: e.userMessage);
    }
  }

  /// Starts or stops the Android `connectedDevice` foreground service based on preferences & Wi-Fi state.
  Future<void> syncBackgroundService() async {
    final prefs = ref.read(appPreferencesProvider);
    final fg = ref.read(foregroundMonitorServiceProvider);
    final profile = state.activeProfile;

    if (!prefs.backgroundMonitoringEnabled ||
        profile == null ||
        state.isOffNetwork) {
      await fg.stop();
      return;
    }

    await fg.startOrUpdate(
      profile: profile,
      pollingIntervalSeconds: prefs.pollingIntervalSeconds,
      latestStatus: state.status,
      latestBalance: state.latestBalance,
    );
    _startForegroundUiTimer();
  }

  /// Refreshes active Wi-Fi SSID & gateway IP snapshot (e.g. immediately after Location permission grant).
  Future<void> refreshCurrentWifi() async {
    final wifi = await ref.read(gatewayDetectorProvider).getCurrentNetwork();
    state = state.copyWith(currentWifi: wifi);
  }

  /// Runs a sanitized live gateway probe for the Diagnostics Console (FR-10).
  Future<String> runDiagnosticProbe() async {
    final profile = state.activeProfile;
    final wifi = await ref.read(gatewayDetectorProvider).getCurrentNetwork();
    state = state.copyWith(currentWifi: wifi);

    String output;
    if (profile != null) {
      output = await ref.read(mifiRepositoryProvider).runDiagnosticProbe(profile);
    } else if (wifi.hasUsableGateway) {
      final ip = wifi.gatewayIp!;
      final results = StringBuffer('Gateway: $ip (SSID: ${wifi.ssid ?? 'unknown'})\n');
      for (final driver
          in ref.read(driverDetectorProvider).registeredHardwareDrivers) {
        final matched = await driver.probe(ip);
        results.writeln(
          '${driver.driverType.displayName}: ${matched ? 'MATCH' : 'no match'}',
        );
      }

      // Raw sanitized root + common endpoint inspection for unsupported firmware debugging
      final client = MiFiHttpClientFactory.create();
      try {
        final rootRes = await client.dio.get<String>('http://$ip/');
        final body = (rootRes.data ?? '').replaceAll(RegExp(r'\s+'), ' ');
        final snippet = body.length > 350 ? '${body.substring(0, 350)}...' : body;
        results.writeln('GET / -> HTTP ${rootRes.statusCode}');
        results.writeln('  Body: $snippet');

        final reqprocRes = await client.dio.get<String>(
          'http://$ip/reqproc/proc_get?isTest=false&cmd=loginfo,battery_pers,battery_vol_percent,signalbar,network_type&multi_data=1',
        );
        results.writeln(
          'GET /reqproc/proc_get -> HTTP ${reqprocRes.statusCode}: ${reqprocRes.data ?? ''}',
        );
      } catch (e) {
        results.writeln('Raw probe error: $e');
      } finally {
        client.dio.close();
      }
      output = results.toString();
    } else {
      output = 'No active MiFi profile and no private Wi-Fi gateway detected.';
    }

    final sanitized = TelemetryFormatters.redactSensitiveText(output);
    state = state.copyWith(lastProbeOutput: sanitized);
    await _logDiagnostic(
      'probe',
      'Ran gateway probe (${profile?.gatewayIp ?? wifi.gatewayIp ?? 'n/a'})',
      payload: sanitized,
      severity: DiagnosticSeverity.info,
    );
    return sanitized;
  }

  /// Exports a fully redacted JSON diagnostic report (passwords & tokens stripped).
  String buildRedactedDiagnosticReport() {
    final profile = state.activeProfile;
    final payload = {
      'app': 'MyFi',
      'generatedAt': DateTime.now().toIso8601String(),
      'wifi': {
        'isConnectedToWifi': state.currentWifi?.isConnectedToWifi ?? false,
        'ssid': state.currentWifi?.ssid,
        'gatewayIp': state.currentWifi?.gatewayIp,
      },
      'activeProfile': profile == null
          ? null
          : {
              'name': profile.name,
              'ssid': profile.ssid,
              'gatewayIp': profile.gatewayIp,
              'driverType': profile.driverType.name,
              'carrier': state.effectiveCarrier.name,
              'deviceModel': profile.deviceModel,
              'hasCredentials': profile.hasCredentials,
            },
      'lastStatus': state.status?.toJson(),
      'lastProbeOutput': state.lastProbeOutput,
      'liveTrace': MyFiLog.recentLines,
      'logs': state.diagnosticLogs.take(40).map((e) => e.toExportJson()).toList(),
    };
    final pretty = const JsonEncoder.withIndent('  ').convert(payload);
    return TelemetryFormatters.redactSensitiveText(pretty);
  }

  Future<void> clearDiagnostics() async {
    await ref.read(balanceHistoryRepositoryProvider).clearDiagnosticLogs();
    state = state.copyWith(diagnosticLogs: const []);
  }

  Future<void> _logDiagnostic(
    String category,
    String message, {
    String? payload,
    DiagnosticSeverity severity = DiagnosticSeverity.info,
  }) async {
    try {
      final entry = DiagnosticEntry(
        timestamp: DateTime.now(),
        category: category,
        message: message,
        payloadSnippet: payload,
        severity: severity,
      );
      await ref.read(balanceHistoryRepositoryProvider).addDiagnosticLog(entry);
      final updated =
          await ref.read(balanceHistoryRepositoryProvider).getDiagnosticLogs();
      state = state.copyWith(diagnosticLogs: updated);
    } catch (_) {}
  }
}

final mifiControllerProvider = NotifierProvider<MiFiController, MiFiAppState>(
  MiFiController.new,
);
