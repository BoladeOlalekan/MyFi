import '../../core/constants/carrier_constants.dart';
import '../../domain/entities/data_balance.dart';
import 'carrier_parser.dart';

/// Nigerian Airtel balance parser (`*323#`, `*310#`, `*310*1#`, passive SMS).
///
/// Handles standard Airtel monthly/weekly/SmartTRYBE/Binge/Router bundles,
/// bonus/night allocations, Main Account Bal in Naira, expiry dates, and
/// graceful fallback on unrecognized templates.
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

    double? mainDataMb = _extractAirtelMainData(cleaned);
    final bonusDataMb = CarrierRegexHelpers.extractBonusDataMb(cleaned);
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

  double? _extractAirtelMainData(String text) {
    final patterns = [
      // e.g. "Dear Customer, your data balance is 8.75GB valid till 24/01/2027"
      RegExp(
        r'(?:your\s+)?(?:active\s+)?data\s*bal(?:ance)?\s*(?:is|:|=)\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
        caseSensitive: false,
      ),
      // e.g. "SmartTRYBE: 1.5GB", "Binge Plan: 2048MB", "Router Plan: 15GB"
      RegExp(
        r'(?:SmartTRYBE|Binge\s*Plan|Router\s*Plan|Mega\s*Plan|Monthly\s*Bundle|Corporate\s*Data)\s*(?:bal(?:ance)?)?\s*(?:is|:|=)?\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
        caseSensitive: false,
      ),
      // e.g. "You have 3.25GB remaining"
      RegExp(
        r'you\s+have\s+([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)\s*(?:data\s*)?(?:left|remaining)',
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
      r'(SmartTRYBE|Binge\s+Plan|Router\s+Plan|Mega\s+Plan|Monthly\s+Bundle|Corporate\s+Data)',
      caseSensitive: false,
    ).firstMatch(text);
    return match?.group(1);
  }
}
