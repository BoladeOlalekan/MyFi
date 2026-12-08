import '../../core/constants/carrier_constants.dart';
import '../../domain/entities/data_balance.dart';
import 'carrier_parser.dart';

/// Nigerian MTN balance parser (`*323*4#`, `*323#`, `*310#`, SMS `2` -> `323`).
///
/// Handles single- and multi-bundle replies including Monthly/Weekly/Daily plans,
/// Broadband / 4G MiFi / Router / MiFi Offer / HyNetflex bundles, SME/Corporate
/// Gifting/DataShare bundles, Data Bonus / YouTube Night / Social data, Naira
/// airtime (`Main Bal: N...` and `main account: N...`), zero-balance notices,
/// and graceful fallback to `isUnparsed: true`.
class MtnParser extends CarrierBalanceParser {
  @override
  CarrierType get carrier => CarrierType.mtn;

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
          r'no\s+active\s+data|data\s+bundle\s+has\s+been\s+exhausted|data\s*bal(?:ance)?\s*(?:is|:|=)?\s*0(?:\.0+)?\s*(?:MB|GB)',
          caseSensitive: false,
        ).hasMatch(cleaned)) {
      mainDataMb = 0.0;
    }

    final isUnparsed =
        mainDataMb == null && bonusDataMb == null && airtime == null;

    return DataBalance(
      profileId: profileId,
      carrier: CarrierType.mtn,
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
    final planMatch = RegExp(
      r'((?:Monthly|Weekly|Daily)\s+Broadband(?:\s+Plan)?|(?:4G|5G)\s+Broadband(?:\s+Plan)?|Broadband\s+Plan|MiFi\s+(?:Data\s+)?Offer|Router\s+Plan|MiFi\s+Plan|HyNetflex|Monthly\s+Plan|Weekly\s+Plan|Daily\s+Plan|SME\s+Data|Corporate\s+Gifting|Data\s+Gifting|Always\s+On)',
      caseSensitive: false,
    ).firstMatch(text);
    return planMatch?.group(1);
  }
}
