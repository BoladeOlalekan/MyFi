/// Battery state telemetry reported by a MiFi router.
library;

enum BatteryChargingState {
  discharging,
  charging,
  full,
  noBattery,
  unknown;

  bool get isChargingOrFull =>
      this == BatteryChargingState.charging ||
      this == BatteryChargingState.full;

  String get label => switch (this) {
        BatteryChargingState.discharging => 'On Battery',
        BatteryChargingState.charging => 'Charging',
        BatteryChargingState.full => 'Full',
        BatteryChargingState.noBattery => 'AC Power',
        BatteryChargingState.unknown => 'Unknown',
      };
}

class BatteryInfo {
  const BatteryInfo({
    required this.percentage,
    required this.chargingState,
    this.estimatedRuntime,
    this.drainRatePercentPerHour,
  });

  final int percentage;
  final BatteryChargingState chargingState;
  final Duration? estimatedRuntime;
  final double? drainRatePercentPerHour;

  bool get isCharging => chargingState == BatteryChargingState.charging;
  bool get isFull =>
      chargingState == BatteryChargingState.full ||
      (percentage >= 100 && chargingState.isChargingOrFull);

  BatteryInfo copyWith({
    int? percentage,
    BatteryChargingState? chargingState,
    Duration? estimatedRuntime,
    double? drainRatePercentPerHour,
    bool clearEstimates = false,
  }) {
    return BatteryInfo(
      percentage: percentage ?? this.percentage,
      chargingState: chargingState ?? this.chargingState,
      estimatedRuntime:
          clearEstimates ? null : (estimatedRuntime ?? this.estimatedRuntime),
      drainRatePercentPerHour: clearEstimates
          ? null
          : (drainRatePercentPerHour ?? this.drainRatePercentPerHour),
    );
  }

  Map<String, dynamic> toJson() => {
        'percentage': percentage,
        'chargingState': chargingState.name,
        'estimatedRuntimeMinutes': estimatedRuntime?.inMinutes,
        'drainRatePercentPerHour': drainRatePercentPerHour,
      };

  factory BatteryInfo.fromJson(Map<String, dynamic> json) {
    final mins = json['estimatedRuntimeMinutes'] as int?;
    return BatteryInfo(
      percentage: (json['percentage'] as num?)?.toInt().clamp(0, 100) ?? 0,
      chargingState: BatteryChargingState.values.firstWhere(
        (e) => e.name == json['chargingState'],
        orElse: () => BatteryChargingState.unknown,
      ),
      estimatedRuntime: mins != null ? Duration(minutes: mins) : null,
      drainRatePercentPerHour:
          (json['drainRatePercentPerHour'] as num?)?.toDouble(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is BatteryInfo &&
          percentage == other.percentage &&
          chargingState == other.chargingState &&
          estimatedRuntime == other.estimatedRuntime &&
          drainRatePercentPerHour == other.drainRatePercentPerHour;

  @override
  int get hashCode => Object.hash(
        percentage,
        chargingState,
        estimatedRuntime,
        drainRatePercentPerHour,
      );
}
