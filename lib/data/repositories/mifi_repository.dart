import '../../core/errors/mifi_exceptions.dart';
import '../../core/security/secure_credential_store.dart';
import '../../core/utils/debug_logger.dart';
import '../../domain/entities/battery_info.dart';
import '../../domain/entities/connected_client.dart';
import '../../domain/entities/mifi_credentials.dart';
import '../../domain/entities/mifi_profile.dart';
import '../../domain/entities/mifi_status.dart';
import '../../domain/entities/sms_message.dart';
import '../drivers/driver_detector.dart';
import '../drivers/mifi_driver.dart';

/// Coordinates hardware drivers, secure credentials, and live battery drain analytics.
class MiFiRepository {
  MiFiRepository({
    required DriverDetector driverDetector,
    required CredentialStore credentialStore,
  })  : _driverDetector = driverDetector,
        _credentialStore = credentialStore;

  final DriverDetector _driverDetector;
  final CredentialStore _credentialStore;

  /// Tracks recent discharging samples per profile to estimate remaining runtime.
  final Map<String, List<({DateTime at, int percent})>> _batterySamples = {};

  MiFiDriver driverFor(MiFiProfile profile) =>
      _driverDetector.getDriver(profile.driverType);

  Future<MiFiStatus> fetchStatus(MiFiProfile profile) async {
    final driver = driverFor(profile);
    final creds = profile.hasCredentials
        ? await _credentialStore.readCredentials(profile.id)
        : null;

    var status = await driver.fetchStatus(
      profile.gatewayIp,
      credentials: creds,
    );

    // Enrich discharging battery status with live drain rate / estimated runtime
    status = _enrichBatteryTrend(profile.id, status);
    return status;
  }

  Future<bool> verifyAndSaveCredentials(
    MiFiProfile profile,
    MiFiCredentials credentials,
  ) async {
    final driver = driverFor(profile);
    final valid = await driver.verifyCredentials(
      profile.gatewayIp,
      credentials,
    );
    if (valid) {
      await _credentialStore.saveCredentials(profile.id, credentials);
    }
    return valid;
  }

  Future<void> clearCredentials(String profileId) =>
      _credentialStore.deleteCredentials(profileId);

  Future<MiFiCredentials?> loadCredentials(String profileId) =>
      _credentialStore.readCredentials(profileId);

  Future<List<ConnectedClient>> fetchConnectedClients(
    MiFiProfile profile,
  ) async {
    final creds = await _requireCredentials(profile);
    return driverFor(profile).fetchConnectedClients(profile.gatewayIp, creds);
  }

  Future<List<SmsMessage>> fetchRecentSms(
    MiFiProfile profile, {
    int count = 20,
  }) async {
    final creds = await _requireCredentials(profile);
    return driverFor(profile)
        .fetchRecentSms(profile.gatewayIp, creds, count: count);
  }

  Future<String> sendUssd(MiFiProfile profile, String ussdCode) async {
    final creds = await _requireCredentials(profile);
    return driverFor(profile).sendUssd(profile.gatewayIp, creds, ussdCode);
  }

  Future<void> sendSms(
    MiFiProfile profile,
    String recipient,
    String body,
  ) async {
    final creds = await _requireCredentials(profile);
    return driverFor(profile)
        .sendSms(profile.gatewayIp, creds, recipient, body);
  }

  Future<String> runDiagnosticProbe(MiFiProfile profile) =>
      driverFor(profile).runDiagnosticProbe(profile.gatewayIp);

  Future<MiFiCredentials> _requireCredentials(MiFiProfile profile) async {
    final creds = await _credentialStore.readCredentials(profile.id);
    if (creds == null || creds.isEmpty) {
      throw const MiFiAuthException(
        message: 'Admin credentials required. Add your router password in Settings.',
        requiresCredentials: true,
      );
    }
    return creds;
  }

  MiFiStatus _enrichBatteryTrend(String profileId, MiFiStatus status) {
    final battery = status.battery;
    if (battery.chargingState != BatteryChargingState.discharging) {
      _batterySamples.remove(profileId);
      return status;
    }

    // If driver already supplied a calculated estimate (e.g., MockMiFiDriver), preserve it
    if (battery.estimatedRuntime != null &&
        battery.drainRatePercentPerHour != null) {
      return status;
    }

    final samples = _batterySamples.putIfAbsent(profileId, () => []);
    final now = status.fetchedAt;

    // Reset baseline if battery % jumped upward while discharging (ADC jitter / brief plug)
    if (samples.isNotEmpty && battery.percentage > samples.first.percent) {
      samples.clear();
    }

    // Prune samples older than 60 minutes (never evict recent baseline due to fast 5s polling!)
    samples.removeWhere((s) => now.difference(s.at) > const Duration(minutes: 60));

    // Record first sample, every percentage change, or at most once per 30 seconds
    if (samples.isEmpty ||
        samples.last.percent != battery.percentage ||
        now.difference(samples.last.at).inSeconds >= 30) {
      samples.add((at: now, percent: battery.percentage));
    }

    if (samples.length < 2) return status;

    final oldest = samples.first;
    final newest = samples.last;
    final elapsedMinutes = newest.at.difference(oldest.at).inSeconds / 60.0;
    final droppedPercent = oldest.percent - newest.percent;

    // Require either >=2 min with >=1% drop, or >=1 min with >=2% drop for reliable estimate
    final hasEnoughWindow = (elapsedMinutes >= 2.0 && droppedPercent >= 1) ||
        (elapsedMinutes >= 1.0 && droppedPercent >= 2);

    if (hasEnoughWindow) {
      final rawDrainPerHour = (droppedPercent / elapsedMinutes) * 60.0;
      final drainPerHour = rawDrainPerHour.clamp(1.0, 60.0);
      final remainingHours = newest.percent / drainPerHour;
      final remainingMinutes = (remainingHours * 60).round().clamp(1, 2400);
      MyFiLog.d(
        'Battery',
        'Drain measured: -$droppedPercent% in ${elapsedMinutes.toStringAsFixed(1)}m => ${drainPerHour.toStringAsFixed(1)}%/hr (~${remainingMinutes}m left)',
      );
      return status.copyWith(
        battery: battery.copyWith(
          drainRatePercentPerHour: double.parse(drainPerHour.toStringAsFixed(1)),
          estimatedRuntime: Duration(minutes: remainingMinutes),
        ),
      );
    }

    return status;
  }
}
