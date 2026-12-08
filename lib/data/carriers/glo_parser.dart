import '../../core/constants/carrier_constants.dart';
import '../../domain/entities/data_balance.dart';
import 'carrier_parser.dart';

/// Nigerian Glo balance parser (`*323#`, `*310#`, SMS `INFO` -> `312`).
///
/// Handles Glo's signature `X GB + Y GB Night/Bonus` format, Mega Data,
/// Campus Booster, Gifted/SME bundles, Main Bal in Naira, expiry dates,
/// and graceful fallback on unrecognized templates.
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

    double? mainDataMb = _extractGloMainData(cleaned);
    final bonusDataMb = CarrierRegexHelpers.extractBonusDataMb(cleaned);
    final airtime = CarrierRegexHelpers.extractAirtimeNaira(cleaned);
    final expiry = CarrierRegexHelpers.extractExpiry(cleaned);
    final planName = _extractPlanName(cleaned);

    if (mainDataMb == null &&
        RegExp(
          r'no\s+active\s+data|data\s+plan\s+has\s+expired|0(?:\.0+)?\s*(?:MB|GB)',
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

  double? _extractGloMainData(String text) {
    final patterns = [
      // e.g. "Your current data balance is 18.25GB + 2.00GB Night Bonus"
      RegExp(
        r'(?:your\s+)?(?:current\s+)?data\s*bal(?:ance)?\s*(?:is|:|=)\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
        caseSensitive: false,
      ),
      // e.g. "Mega Data: 10GB", "Gifted Data: 3.5GB", "Campus Booster: 5.5GB"
      RegExp(
        r'(?:Mega\s*Data|Campus\s*Booster|Gifted\s*Data|SME\s*Data|My-G\s*Bundle|Always\s*Macro)\s*(?:bal(?:ance)?)?\s*(?:is|:|=)?\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
        caseSensitive: false,
      ),
      // e.g. "Remaining volume: 720MB"
      RegExp(
        r'(?:remaining\s*(?:data|volume)|volume\s*left)\s*(?:is|:|=)?\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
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
    final match = RegExp(
      r'(Mega\s+Data|Campus\s+Booster|Gifted\s+Data|SME\s+Data|My-G\s+Bundle)',
      caseSensitive: false,
    ).firstMatch(text);
    return match?.group(1);
  }
}
