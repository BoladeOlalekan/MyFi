import '../../core/constants/network_constants.dart';

/// User-configurable polling, theme, and threshold alert preferences (FR-05).
class AppPreferences {
  const AppPreferences({
    this.pollingIntervalSeconds = NetworkConstants.defaultPollingIntervalSeconds,
    this.lowBatteryWarningThreshold = 20,
    this.criticalBatteryThreshold = 10,
    this.fullChargeAlertEnabled = true,
    this.lowBatteryAlertsEnabled = true,
    this.lowDataAlertEnabled = true,
    this.lowDataThresholdMb = 500,
    this.backgroundMonitoringEnabled = true,
    this.darkModePreferred = true,
    this.useSystemTheme = false,
  });

  final int pollingIntervalSeconds;
  final int lowBatteryWarningThreshold;
  final int criticalBatteryThreshold;
  final bool fullChargeAlertEnabled;
  final bool lowBatteryAlertsEnabled;
  final bool lowDataAlertEnabled;
  final double lowDataThresholdMb;
  final bool backgroundMonitoringEnabled;
  final bool darkModePreferred;
  final bool useSystemTheme;

  AppPreferences copyWith({
    int? pollingIntervalSeconds,
    int? lowBatteryWarningThreshold,
    int? criticalBatteryThreshold,
    bool? fullChargeAlertEnabled,
    bool? lowBatteryAlertsEnabled,
    bool? lowDataAlertEnabled,
    double? lowDataThresholdMb,
    bool? backgroundMonitoringEnabled,
    bool? darkModePreferred,
    bool? useSystemTheme,
  }) {
    return AppPreferences(
      pollingIntervalSeconds:
          pollingIntervalSeconds ?? this.pollingIntervalSeconds,
      lowBatteryWarningThreshold:
          lowBatteryWarningThreshold ?? this.lowBatteryWarningThreshold,
      criticalBatteryThreshold:
          criticalBatteryThreshold ?? this.criticalBatteryThreshold,
      fullChargeAlertEnabled:
          fullChargeAlertEnabled ?? this.fullChargeAlertEnabled,
      lowBatteryAlertsEnabled:
          lowBatteryAlertsEnabled ?? this.lowBatteryAlertsEnabled,
      lowDataAlertEnabled: lowDataAlertEnabled ?? this.lowDataAlertEnabled,
      lowDataThresholdMb: lowDataThresholdMb ?? this.lowDataThresholdMb,
      backgroundMonitoringEnabled:
          backgroundMonitoringEnabled ?? this.backgroundMonitoringEnabled,
      darkModePreferred: darkModePreferred ?? this.darkModePreferred,
      useSystemTheme: useSystemTheme ?? this.useSystemTheme,
    );
  }
}
