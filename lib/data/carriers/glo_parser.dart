import '../../core/constants/carrier_constants.dart';
import '../../domain/entities/data_balance.dart';
import 'carrier_parser.dart';

/// Nigerian Glo balance parser (`*323#`, `*310#`, SMS `INFO` -> `312`).
///
/// Handles single- and multi-bundle Glo replies including `X GB + Y GB Night/Bonus`,
/// Mega Data, Campus Booster, Gifted/SME/MiFi bundles, Main Bal in Naira,
/// expiry dates, and graceful fallback on unrecognized templates.
class GloParser extends CarrierBalanceParser {
  @override
  CarrierType get carrier => CarrierType.glo;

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
    final planName = _extractPlanName(cleaned);

    if (mainDataMb == null &&
        RegExp(
          r'no\s+active\s+data|data\s+plan\s+has\s+expired|data\s*bal(?:ance)?\s*(?:is|:|=)?\s*0(?:\.0+)?\s*(?:MB|GB)',
          caseSensitive: false,
        ).hasMatch(cleaned)) {
      mainDataMb = 0.0;
    }

    final isUnparsed =
        mainDataMb == null && bonusDataMb == null && airtime == null;

    return DataBalance(
      profileId: profileId,
      carrier: CarrierType.glo,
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

  String? _extractPlanName(String text) {
    final match = RegExp(
      r'(Mega\s+Data|Campus\s+Booster|Gifted\s+Data|SME\s+Data|My-G\s+Bundle|Always\s+Macro)',
      caseSensitive: false,
    ).firstMatch(text);
    return match?.group(1);
  }
}
