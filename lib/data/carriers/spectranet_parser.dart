import '../../core/constants/carrier_constants.dart';
import '../../domain/entities/data_balance.dart';
import 'carrier_parser.dart';

/// Nigerian Spectranet 4G LTE broadband balance & usage-alert SMS parser.
class SpectranetParser extends CarrierBalanceParser {
  @override
  CarrierType get carrier => CarrierType.spectranet;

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
    final walletNaira = CarrierRegexHelpers.extractAirtimeNaira(cleaned);
    final expiry = CarrierRegexHelpers.extractExpiry(cleaned);
    final planName = RegExp(
      r'(Unified\s+Value|Always\s+On|Mega\s+Value|Unlimited\s+Plan|Freedom\s+Plan)',
      caseSensitive: false,
    ).firstMatch(cleaned)?.group(1);

    if (mainDataMb == null &&
        RegExp(r'exhausted|0(?:\.0+)?\s*(?:MB|GB)\s*(?:left|remaining)', caseSensitive: false)
            .hasMatch(cleaned)) {
      mainDataMb = 0.0;
    }

    final isUnparsed =
        mainDataMb == null && bonusDataMb == null && walletNaira == null;

    return DataBalance(
      profileId: profileId,
      carrier: CarrierType.spectranet,
      mainDataMb: mainDataMb,
      bonusDataMb: bonusDataMb,
      airtimeNaira: walletNaira,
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
        r'(?:data\s*bal(?:ance)?|available\s*data|remaining\s*(?:data|volume))\s*(?:is|:|=)?\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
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
