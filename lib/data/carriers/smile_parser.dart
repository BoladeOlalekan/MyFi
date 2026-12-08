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

    double? mainDataMb = _extractMainData(cleaned);
    final bonusDataMb = CarrierRegexHelpers.extractBonusDataMb(cleaned);
    final airtime = CarrierRegexHelpers.extractAirtimeNaira(cleaned);
    final expiry = CarrierRegexHelpers.extractExpiry(cleaned);
    final planName = RegExp(
      r'(SmileData|SmileLite|SmileVoice|AnyTime|BumpaValue|Bigga\s+Plan)',
      caseSensitive: false,
    ).firstMatch(cleaned)?.group(1);

    if (mainDataMb == null &&
        RegExp(r'exhausted|depleted|0(?:\.0+)?\s*(?:MB|GB)', caseSensitive: false)
            .hasMatch(cleaned)) {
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

  double? _extractMainData(String text) {
    final patterns = [
      RegExp(
        r'(?:SmileData|data\s*bal(?:ance)?|remaining\s*data|bundle\s*bal(?:ance)?)\s*(?:is|:|=)?\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
        caseSensitive: false,
      ),
      RegExp(
        r'([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)\s*(?:data\s*)?(?:left|remaining)',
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
}
