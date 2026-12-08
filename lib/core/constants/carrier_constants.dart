/// Nigerian telecom & broadband carrier metadata, NCC USSD codes, and SMS triggers.
library;

enum CarrierType {
  mtn,
  airtel,
  glo,
  nineMobile,
  spectranet,
  smile,
  unknown;

  String get displayName => switch (this) {
        CarrierType.mtn => 'MTN',
        CarrierType.airtel => 'Airtel',
        CarrierType.glo => 'Glo',
        CarrierType.nineMobile => '9mobile',
        CarrierType.spectranet => 'Spectranet',
        CarrierType.smile => 'Smile',
        CarrierType.unknown => 'Unknown Carrier',
      };

  /// Harmonized NCC primary data USSD code (null for pure LTE data ISPs).
  String? get primaryDataUssd => switch (this) {
        CarrierType.mtn => '*323*4#',
        CarrierType.airtel => '*323#',
        CarrierType.glo => '*323#',
        CarrierType.nineMobile => '*323#',
        CarrierType.spectranet => null,
        CarrierType.smile => null,
        CarrierType.unknown => null,
      };

  /// Secondary/fallback data USSD code if primary fails.
  String? get fallbackDataUssd => switch (this) {
        CarrierType.mtn => '*323#',
        CarrierType.nineMobile => '*228#',
        _ => null,
      };

  /// Harmonized NCC airtime balance USSD code.
  String? get airtimeUssd => switch (this) {
        CarrierType.mtn => '*310#',
        CarrierType.airtel => '*310#',
        CarrierType.glo => '*310#',
        CarrierType.nineMobile => '*310#',
        CarrierType.spectranet => null,
        CarrierType.smile => null,
        CarrierType.unknown => null,
      };

  /// Optional bonus balance USSD code.
  String? get bonusUssd => switch (this) {
        CarrierType.airtel => '*310*1#',
        _ => null,
      };

  /// SMS fallback recipient & body when USSD is unsupported or times out.
  ({String recipient, String body})? get smsBalanceTrigger => switch (this) {
        CarrierType.mtn => (recipient: '323', body: '2'),
        CarrierType.glo => (recipient: '312', body: 'INFO'),
        CarrierType.nineMobile => (recipient: '228', body: 'INFO'),
        CarrierType.airtel => null,
        CarrierType.spectranet => null,
        CarrierType.smile => null,
        CarrierType.unknown => null,
      };

  /// Known SMS sender IDs for filtering carrier balance messages.
  List<String> get knownSenderIds => switch (this) {
        CarrierType.mtn => const ['MTN', '131', '323', 'MTN-NG', 'MTN NG', 'MTNN'],
        CarrierType.airtel => const ['Airtel', '141', '323', 'AirtelNG', 'AIRTEL'],
        CarrierType.glo => const ['Glo', '127', '312', '323', 'GLO', 'GloNG'],
        CarrierType.nineMobile => const ['9mobile', 'Etisalat', '228', '323', 'T2'],
        CarrierType.spectranet => const ['Spectranet', 'SPECTRANET', 'SpecNet'],
        CarrierType.smile => const ['Smile', 'SmileNG', 'SMILE'],
        CarrierType.unknown => const [],
      };

  /// Detect carrier from PLMN numeric code or operator name returned by MiFi.
  static CarrierType detectFromOperator({
    String? operatorName,
    String? plmnNumeric,
  }) {
    final numeric = (plmnNumeric ?? '').trim();
    if (numeric == '62130') return CarrierType.mtn;
    if (numeric == '62120') return CarrierType.airtel;
    if (numeric == '62150') return CarrierType.glo;
    if (numeric == '62160') return CarrierType.nineMobile;
    if (numeric == '62127') return CarrierType.smile;

    final name = (operatorName ?? '').toLowerCase();
    if (name.contains('mtn')) return CarrierType.mtn;
    if (name.contains('airtel') ||
        name.contains('zain') ||
        name.contains('celtel')) {
      return CarrierType.airtel;
    }
    if (name.contains('glo') || name.contains('globacom')) {
      return CarrierType.glo;
    }
    if (name.contains('9mobile') ||
        name.contains('etisalat') ||
        name.contains('emts') ||
        name == 't2') {
      return CarrierType.nineMobile;
    }
    if (name.contains('spectranet')) return CarrierType.spectranet;
    if (name.contains('smile')) return CarrierType.smile;
    return CarrierType.unknown;
  }

  static CarrierType fromStorageKey(String? key) {
    return CarrierType.values.firstWhere(
      (c) => c.name == key,
      orElse: () => CarrierType.unknown,
    );
  }
}
