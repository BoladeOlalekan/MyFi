import '../../core/constants/carrier_constants.dart';

/// How the carrier balance snapshot was obtained.
enum BalanceSource {
  passiveSms,
  activeUssd,
  smsFallback;

  String get label => switch (this) {
        BalanceSource.passiveSms => 'Passive SMS',
        BalanceSource.activeUssd => 'USSD Query',
        BalanceSource.smsFallback => 'SMS Trigger',
      };
}

/// Structured telecom data and airtime balance parsed from carrier SMS or USSD.
///
/// If regex parsing cannot extract structured metrics (e.g. carrier template
/// changed), [isUnparsed] is `true` and [rawText] is preserved verbatim so the
/// user always sees their balance without crashes or data loss.
class DataBalance {
  const DataBalance({
    this.id,
    required this.profileId,
    required this.carrier,
    this.mainDataMb,
    this.bonusDataMb,
    this.airtimeNaira,
    this.planName,
    this.expiresAt,
    this.expiryLabel,
    required this.rawText,
    required this.source,
    required this.syncedAt,
    this.isUnparsed = false,
  });

  final int? id;
  final String profileId;
  final CarrierType carrier;

  /// Main active data balance in megabytes (`1 GB = 1024 MB`).
  final double? mainDataMb;

  /// Bonus / night / social / YouTube / SME bonus data in megabytes.
  final double? bonusDataMb;

  /// Main airtime balance in Nigerian Naira (₦).
  final double? airtimeNaira;

  final String? planName;
  final DateTime? expiresAt;
  final String? expiryLabel;
  final String rawText;
  final BalanceSource source;
  final DateTime syncedAt;

  /// True when raw carrier text could not be cleanly mapped to structured fields.
  final bool isUnparsed;

  double? get totalDataMb {
    if (mainDataMb == null && bonusDataMb == null) return null;
    return (mainDataMb ?? 0) + (bonusDataMb ?? 0);
  }

  DataBalance copyWith({
    int? id,
    String? profileId,
    CarrierType? carrier,
    double? mainDataMb,
    double? bonusDataMb,
    double? airtimeNaira,
    String? planName,
    DateTime? expiresAt,
    String? expiryLabel,
    String? rawText,
    BalanceSource? source,
    DateTime? syncedAt,
    bool? isUnparsed,
  }) {
    return DataBalance(
      id: id ?? this.id,
      profileId: profileId ?? this.profileId,
      carrier: carrier ?? this.carrier,
      mainDataMb: mainDataMb ?? this.mainDataMb,
      bonusDataMb: bonusDataMb ?? this.bonusDataMb,
      airtimeNaira: airtimeNaira ?? this.airtimeNaira,
      planName: planName ?? this.planName,
      expiresAt: expiresAt ?? this.expiresAt,
      expiryLabel: expiryLabel ?? this.expiryLabel,
      rawText: rawText ?? this.rawText,
      source: source ?? this.source,
      syncedAt: syncedAt ?? this.syncedAt,
      isUnparsed: isUnparsed ?? this.isUnparsed,
    );
  }

  Map<String, dynamic> toDbMap() => {
        if (id != null) 'id': id,
        'profile_id': profileId,
        'carrier': carrier.name,
        'main_data_mb': mainDataMb,
        'bonus_data_mb': bonusDataMb,
        'airtime_naira': airtimeNaira,
        'plan_name': planName,
        'expires_at': expiresAt?.toIso8601String(),
        'expiry_label': expiryLabel,
        'raw_text': rawText,
        'source': source.name,
        'synced_at': syncedAt.toIso8601String(),
        'is_unparsed': isUnparsed ? 1 : 0,
      };

  factory DataBalance.fromDbMap(Map<String, dynamic> map) {
    return DataBalance(
      id: map['id'] as int?,
      profileId: map['profile_id'] as String? ?? '',
      carrier: CarrierType.fromStorageKey(map['carrier'] as String?),
      mainDataMb: (map['main_data_mb'] as num?)?.toDouble(),
      bonusDataMb: (map['bonus_data_mb'] as num?)?.toDouble(),
      airtimeNaira: (map['airtime_naira'] as num?)?.toDouble(),
      planName: map['plan_name'] as String?,
      expiresAt: DateTime.tryParse(map['expires_at'] as String? ?? ''),
      expiryLabel: map['expiry_label'] as String?,
      rawText: map['raw_text'] as String? ?? '',
      source: BalanceSource.values.firstWhere(
        (s) => s.name == map['source'],
        orElse: () => BalanceSource.passiveSms,
      ),
      syncedAt: DateTime.tryParse(map['synced_at'] as String? ?? '') ??
          DateTime.now(),
      isUnparsed: (map['is_unparsed'] as int? ?? 0) == 1,
    );
  }
}
