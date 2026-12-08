import '../../core/constants/carrier_constants.dart';
import '../../domain/entities/data_balance.dart';
import 'carrier_parser.dart';

/// Nigerian 9mobile (T2 / formerly Etisalat) balance parser (`*323#`, `*228#`, `*310#`, SMS `INFO` -> `228`).
class NineMobileParser extends CarrierBalanceParser {
  @override
  CarrierType get carrier => CarrierType.nineMobile;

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
      carrier: CarrierType.nineMobile,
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
    return RegExp(
      r'(MoreBlaze|MoreCliq|EasyBlaze|Monthly\s+Plan|Weekly\s+Plan|Daily\s+Plan)',
      caseSensitive: false,
    ).firstMatch(text)?.group(1);
  }
}
