import 'package:flutter_test/flutter_test.dart';
import 'package:mymifi/core/constants/carrier_constants.dart';
import 'package:mymifi/domain/entities/alert_settings.dart';
import 'package:mymifi/domain/entities/battery_info.dart';
import 'package:mymifi/domain/entities/data_balance.dart';
import 'package:mymifi/domain/entities/mifi_profile.dart';
import 'package:mymifi/domain/entities/mifi_status.dart';
import 'package:mymifi/domain/entities/signal_info.dart';
import 'package:mymifi/services/foreground_monitor_service.dart';
import 'package:mymifi/services/notification_service.dart';

MiFiStatus _status(int pct, BatteryChargingState state) => MiFiStatus(
      battery: BatteryInfo(percentage: pct, chargingState: state),
      signal: const SignalInfo(
        bars: 4,
        networkGeneration: NetworkGeneration.fourG,
        detectedCarrier: CarrierType.mtn,
      ),
      connectedClientsCount: 2,
      sessionDownloadBytes: 50 * 1024 * 1024,
      sessionUploadBytes: 10 * 1024 * 1024,
      fetchedAt: DateTime(2026, 12, 7, 12, 0),
    );

void main() {
  final profile = MiFiProfile(
    id: 'p1',
    name: 'MTN MiFi',
    ssid: 'MTN_4G',
    gatewayIp: '192.168.8.1',
    driverType: MiFiDriverType.huaweiHiLink,
    carrier: CarrierType.mtn,
    createdAt: DateTime(2026, 12, 1),
  );
  const prefs = AppPreferences(
    lowBatteryWarningThreshold: 20,
    criticalBatteryThreshold: 10,
    fullChargeAlertEnabled: true,
    lowBatteryAlertsEnabled: true,
    lowDataAlertEnabled: true,
    lowDataThresholdMb: 500,
  );

  group('ThresholdAlertEvaluator deduplication', () {
    test('fires low battery warning once per discharge cycle and resets on charge',
        () {
      final evaluator = ThresholdAlertEvaluator();

      // Above threshold -> no alert
      expect(
        evaluator.evaluateStatus(
          profile: profile,
          status: _status(35, BatteryChargingState.discharging),
          preferences: prefs,
        ),
        isEmpty,
      );

      // Drops to 19% -> fires warning once
      final first = evaluator.evaluateStatus(
        profile: profile,
        status: _status(19, BatteryChargingState.discharging),
        preferences: prefs,
      );
      expect(first, hasLength(1));
      expect(first.first.kind, ThresholdAlertKind.batteryWarning);

      // Polls again at 18% -> deduplicated (no alert)
      expect(
        evaluator.evaluateStatus(
          profile: profile,
          status: _status(18, BatteryChargingState.discharging),
          preferences: prefs,
        ),
        isEmpty,
      );

      // Drops to 9% -> fires critical once
      final crit = evaluator.evaluateStatus(
        profile: profile,
        status: _status(9, BatteryChargingState.discharging),
        preferences: prefs,
      );
      expect(crit, hasLength(1));
      expect(crit.first.kind, ThresholdAlertKind.batteryCritical);

      // Plugged in -> resets discharging cycle flags
      expect(
        evaluator.evaluateStatus(
          profile: profile,
          status: _status(15, BatteryChargingState.charging),
          preferences: prefs,
        ),
        isEmpty,
      );

      // Discharging again below 20% -> fires warning again
      final secondCycle = evaluator.evaluateStatus(
        profile: profile,
        status: _status(19, BatteryChargingState.discharging),
        preferences: prefs,
      );
      expect(secondCycle, hasLength(1));
      expect(secondCycle.first.kind, ThresholdAlertKind.batteryWarning);
    });

    test('fires full charge alert once at 100% and resets when unplugged', () {
      final evaluator = ThresholdAlertEvaluator();

      final full1 = evaluator.evaluateStatus(
        profile: profile,
        status: _status(100, BatteryChargingState.charging),
        preferences: prefs,
      );
      expect(full1, hasLength(1));
      expect(full1.first.kind, ThresholdAlertKind.batteryFullCharge);

      // Second poll at 100% -> deduplicated
      expect(
        evaluator.evaluateStatus(
          profile: profile,
          status: _status(100, BatteryChargingState.full),
          preferences: prefs,
        ),
        isEmpty,
      );

      // Unplugged -> resets full charge flag
      evaluator.evaluateStatus(
        profile: profile,
        status: _status(99, BatteryChargingState.discharging),
        preferences: prefs,
      );

      // Plugged back in at 100% -> fires again
      final full2 = evaluator.evaluateStatus(
        profile: profile,
        status: _status(100, BatteryChargingState.full),
        preferences: prefs,
      );
      expect(full2, hasLength(1));
    });

    test('deduplicates low data balance alert until top-up exceeds hysteresis',
        () {
      final evaluator = ThresholdAlertEvaluator();
      final lowBal = DataBalance(
        profileId: 'p1',
        carrier: CarrierType.mtn,
        mainDataMb: 350,
        rawText: '350MB left',
        source: BalanceSource.passiveSms,
        syncedAt: DateTime.now(),
      );

      final first = evaluator.evaluateBalance(
        profile: profile,
        balance: lowBal,
        preferences: prefs,
      );
      expect(first?.kind, ThresholdAlertKind.lowDataBalance);

      // Deduplicated
      expect(
        evaluator.evaluateBalance(
          profile: profile,
          balance: lowBal,
          preferences: prefs,
        ),
        isNull,
      );

      // Topped up to 2GB -> resets
      expect(
        evaluator.evaluateBalance(
          profile: profile,
          balance: lowBal.copyWith(mainDataMb: 2048),
          preferences: prefs,
        ),
        isNull,
      );

      // Drops again -> fires
      expect(
        evaluator.evaluateBalance(
          profile: profile,
          balance: lowBal,
          preferences: prefs,
        )?.kind,
        ThresholdAlertKind.lowDataBalance,
      );
    });
  });

  group('ForegroundMonitorService helpers', () {
    test('formats ongoing notification matching FR-04 spec', () {
      final formatted = formatOngoingNotification(
        profile: profile,
        status: _status(64, BatteryChargingState.charging),
        balance: DataBalance(
          profileId: 'p1',
          carrier: CarrierType.mtn,
          mainDataMb: 12.4 * 1024,
          rawText: '12.4GB',
          source: BalanceSource.passiveSms,
          syncedAt: DateTime.now(),
        ),
      );
      expect(
        formatted.title,
        'MTN MiFi • 64% (Charging) • 4G • 12.40 GB left',
      );
      expect(formatted.body, contains('2 devices connected'));
    });

    test('computes exponential backoff capped at 10 minutes', () {
      expect(
        computePollingBackoff(baseIntervalSeconds: 120, consecutiveFailures: 0),
        const Duration(seconds: 120),
      );
      expect(
        computePollingBackoff(baseIntervalSeconds: 120, consecutiveFailures: 1),
        const Duration(seconds: 240),
      );
      expect(
        computePollingBackoff(baseIntervalSeconds: 120, consecutiveFailures: 5),
        const Duration(minutes: 10),
      );
    });
  });
}
