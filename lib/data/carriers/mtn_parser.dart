import '../../core/constants/carrier_constants.dart';
import '../../domain/entities/data_balance.dart';
import 'carrier_parser.dart';

/// Nigerian MTN balance parser (`*323*4#`, `*323#`, `*310#`, SMS `2` -> `323`).
///
/// Handles Monthly/Weekly/Daily bundles, SME/Corporate Gifting/DataShare bundles,
/// YouTube Night / Social / Bonus data, Naira airtime, zero-balance notices,
/// and graceful fallback to `isUnparsed: true` on unrecognized templates.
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

    double? mainDataMb = _extractMtnMainData(cleaned);
    final bonusDataMb = CarrierRegexHelpers.extractBonusDataMb(cleaned);
    final airtime = CarrierRegexHelpers.extractAirtimeNaira(cleaned);
    final expiry = CarrierRegexHelpers.extractExpiry(cleaned);
    final planName = _extractPlanName(cleaned);

    // Handle explicit zero-data messages from MTN
    if (mainDataMb == null &&
        RegExp(
          r'no\s+active\s+data|data\s+bundle\s+has\s+been\s+exhausted|0(?:\.0+)?\s*(?:MB|GB)',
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

  double? _extractMtnMainData(String text) {
    final patterns = [
      // e.g. "Your Data Balance: 12.40GB Monthly Plan" or "Data Balance: 4.5GB"
      RegExp(
        r'(?:your\s+)?(?:main\s+)?data\s*bal(?:ance)?\s*(?:is|:|=)?\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
        caseSensitive: false,
      ),
      // e.g. "SME Data: 4.50GB", "Corporate Gifting: 10GB", "Data Gifting: 2.5GB"
      RegExp(
        r'(?:SME\s*Data|Corporate\s*Gifting|CG\s*Data|Data\s*Gifting|Gifted\s*Data|DataShare|Monthly\s*Plan|Weekly\s*Plan|Daily\s*Plan|Always\s*On)\s*(?:bal(?:ance)?)?\s*(?:is|:|=)\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
        caseSensitive: false,
      ),
      // e.g. "Monthly Plan 12.4GB expires ..."
      RegExp(
        r'(?:Monthly|Weekly|Daily|SME|Gifting|Broadband|HyNetflex)\s+(?:Data\s+)?(?:Plan|Bundle)?\s*[:\-]?\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
        caseSensitive: false,
      ),
    ];

    for (final regex in patterns) {
      final match = regex.firstMatch(text);
      if (match != null) {
        final val = double.tryParse(match.group(1) ?? '');
        final unit = match.group(2);
        if (val != null && unit != null) {
          return CarrierRegexHelpers.toMegabytes(val, unit);
        }
      }
    }

    return CarrierRegexHelpers.extractGenericMainDataMb(text);
  }

  String? _extractPlanName(String text) {
    final planMatch = RegExp(
      r'(Monthly\s+Plan|Weekly\s+Plan|Daily\s+Plan|SME\s+Data|Corporate\s+Gifting|Data\s+Gifting|Always\s+On|Broadband\s+Plan)',
      caseSensitive: false,
    ).firstMatch(text);
    return planMatch?.group(1);
  }
}
