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

    double? mainDataMb = _extractMainData(cleaned);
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

  double? _extractMainData(String text) {
    final patterns = [
      RegExp(
        r'(?:your\s+)?(?:active\s+)?data\s*bal(?:ance)?\s*(?:is|:|=)\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
        caseSensitive: false,
      ),
      RegExp(
        r'(?:MoreBlaze|MoreCliq|EasyBlaze|Monthly\s*Plan|Weekly\s*Plan|Daily\s*Plan)\s*(?:bal(?:ance)?)?\s*(?:is|:|=)?\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
        caseSensitive: false,
      ),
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
    return RegExp(
      r'(MoreBlaze|MoreCliq|EasyBlaze|Monthly\s+Plan|Weekly\s+Plan|Daily\s+Plan)',
      caseSensitive: false,
    ).firstMatch(text)?.group(1);
  }
}
