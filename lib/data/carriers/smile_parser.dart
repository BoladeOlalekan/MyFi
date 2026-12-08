import '../../core/constants/carrier_constants.dart';
import '../../domain/entities/data_balance.dart';
import 'carrier_parser.dart';

/// Nigerian Smile 4G LTE broadband balance & usage-alert SMS parser.
class SmileParser extends CarrierBalanceParser {
  @override
  CarrierType get carrier => CarrierType.smile;

  @override
  DataBalance parse({
    required String profileId,
    required String rawText,
    required BalanceSource source,
    DateTime? timestamp,
  }) {
    final cleaned = rawText.trim();

    final bundles = CarrierRegexHelpers.extractMultiBundleData(cleaned);
    double? mainDataMb = bundles.mainMb;
    final bonusDataMb = bundles.bonusMb;
    final airtime = CarrierRegexHelpers.extractAirtimeNaira(cleaned);
    final expiry = CarrierRegexHelpers.extractExpiry(cleaned);
    final planName = RegExp(
      r'(SmileData|SmileLite|SmileVoice|AnyTime|BumpaValue|Bigga\s+Plan)',
      caseSensitive: false,
    ).firstMatch(cleaned)?.group(1);

    if (mainDataMb == null &&
        RegExp(
          r'exhausted|depleted|data\s*bal(?:ance)?\s*(?:is|:|=)?\s*0(?:\.0+)?\s*(?:MB|GB)',
          caseSensitive: false,
        ).hasMatch(cleaned)) {
      mainDataMb = 0.0;
    }

    final isUnparsed =
        mainDataMb == null && bonusDataMb == null && airtime == null;

    return DataBalance(
      profileId: profileId,
      carrier: CarrierType.smile,
      mainDataMb: mainDataMb,
      bonusDataMb: bonusDataMb,
      airtimeNaira: airtime,
      planName: planName,
      expiresAt: expiry.expiresAt,
      expiryLabel: expiry.expiryLabel,
      rawText: cleaned,
      source: source,
      syncedAt: timestamp ?? DateTime.now(),
      isUnparsed: isUnparsed,
    );
  }
}
