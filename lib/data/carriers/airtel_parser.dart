import '../../core/constants/carrier_constants.dart';
import '../../domain/entities/data_balance.dart';
import 'carrier_parser.dart';

/// Nigerian Airtel balance parser (`*323#`, `*310#`, `*310*1#`, passive SMS).
///
/// Handles single- and multi-bundle Airtel monthly/weekly/SmartTRYBE/Binge/Router/
/// MiFi bundles, bonus/night allocations, Main Account Bal in Naira, expiry dates,
/// and graceful fallback on unrecognized templates.
class AirtelParser extends CarrierBalanceParser {
  @override
  CarrierType get carrier => CarrierType.airtel;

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
          r'no\s+active\s+data|data\s+balance\s+is\s+0(?:\.0+)?\s*(?:MB|GB)|exhausted',
          caseSensitive: false,
        ).hasMatch(cleaned)) {
      mainDataMb = 0.0;
    }

    final isUnparsed =
        mainDataMb == null && bonusDataMb == null && airtime == null;

    return DataBalance(
      profileId: profileId,
      carrier: CarrierType.airtel,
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
      r'(SmartTRYBE|Binge\s+Plan|Router\s+Plan|MiFi\s+Plan|Mega\s+Plan|Monthly\s+Bundle|Corporate\s+Data)',
      caseSensitive: false,
    ).firstMatch(text);
    return match?.group(1);
  }
}
