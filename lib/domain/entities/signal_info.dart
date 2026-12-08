import '../../core/constants/carrier_constants.dart';

/// Cellular signal and radio access network telemetry reported by the MiFi.
enum NetworkGeneration {
  noService,
  twoG,
  threeG,
  fourG,
  fourGPlus,
  fiveG,
  unknown;

  String get badgeLabel => switch (this) {
        NetworkGeneration.noService => 'No Service',
        NetworkGeneration.twoG => '2G',
        NetworkGeneration.threeG => '3G',
        NetworkGeneration.fourG => '4G',
        NetworkGeneration.fourGPlus => '4G+',
        NetworkGeneration.fiveG => '5G',
        NetworkGeneration.unknown => '--',
      };
}

class SignalInfo {
  const SignalInfo({
    required this.bars,
    this.maxBars = 5,
    required this.networkGeneration,
    this.rsrpDbm,
    this.operatorName,
    this.plmnNumeric,
    this.detectedCarrier = CarrierType.unknown,
  });

  final int bars;
  final int maxBars;
  final NetworkGeneration networkGeneration;
  final int? rsrpDbm;
  final String? operatorName;
  final String? plmnNumeric;
  final CarrierType detectedCarrier;

  SignalInfo copyWith({
    int? bars,
    int? maxBars,
    NetworkGeneration? networkGeneration,
    int? rsrpDbm,
    String? operatorName,
    String? plmnNumeric,
    CarrierType? detectedCarrier,
  }) {
    return SignalInfo(
      bars: bars ?? this.bars,
      maxBars: maxBars ?? this.maxBars,
      networkGeneration: networkGeneration ?? this.networkGeneration,
      rsrpDbm: rsrpDbm ?? this.rsrpDbm,
      operatorName: operatorName ?? this.operatorName,
      plmnNumeric: plmnNumeric ?? this.plmnNumeric,
      detectedCarrier: detectedCarrier ?? this.detectedCarrier,
    );
  }

  Map<String, dynamic> toJson() => {
        'bars': bars,
        'maxBars': maxBars,
        'networkGeneration': networkGeneration.name,
        'rsrpDbm': rsrpDbm,
        'operatorName': operatorName,
        'plmnNumeric': plmnNumeric,
        'detectedCarrier': detectedCarrier.name,
      };

  factory SignalInfo.fromJson(Map<String, dynamic> json) {
    return SignalInfo(
      bars: (json['bars'] as num?)?.toInt().clamp(0, 5) ?? 0,
      maxBars: (json['maxBars'] as num?)?.toInt() ?? 5,
      networkGeneration: NetworkGeneration.values.firstWhere(
        (e) => e.name == json['networkGeneration'],
        orElse: () => NetworkGeneration.unknown,
      ),
      rsrpDbm: (json['rsrpDbm'] as num?)?.toInt(),
      operatorName: json['operatorName'] as String?,
      plmnNumeric: json['plmnNumeric'] as String?,
      detectedCarrier:
          CarrierType.fromStorageKey(json['detectedCarrier'] as String?),
    );
  }
}
