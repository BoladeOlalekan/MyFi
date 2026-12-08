import '../../core/constants/carrier_constants.dart';
import '../../domain/entities/data_balance.dart';
import 'airtel_parser.dart';
import 'glo_parser.dart';
import 'mtn_parser.dart';
import 'nine_mobile_parser.dart';
import 'smile_parser.dart';
import 'spectranet_parser.dart';

/// Strategy interface for Nigerian telecom SMS/USSD balance extraction (Section 6).
///
/// Adding a new carrier (e.g., T2 / 9mobile) requires adding only one new class
/// implementing [CarrierBalanceParser] and registering it in [CarrierParserRegistry].
abstract class CarrierBalanceParser {
  CarrierType get carrier;

  /// Returns true if the SMS sender matches this carrier's known sender IDs.
  bool matchesSender(String sender) {
    final normalized = sender.trim().toLowerCase();
    return carrier.knownSenderIds
        .any((id) => normalized == id.toLowerCase() || normalized.contains(id.toLowerCase()));
  }

  /// Heuristic check filtering out promotional spam from real balance notifications.
  bool looksLikeBalanceMessage(String text) {
    final lower = text.toLowerCase();
    return lower.contains('balance') ||
        lower.contains('bal:') ||
        lower.contains('bal is') ||
        lower.contains('data bal') ||
        lower.contains('remaining') ||
        lower.contains('valid till') ||
        lower.contains('expires') ||
        lower.contains('expiring') ||
        lower.contains('mb') ||
        lower.contains('gb') ||
        lower.contains('airtime') ||
        lower.contains('main bal');
  }

  /// Extracts structured data/bonus/airtime/expiry from raw carrier SMS or USSD text.
  ///
  /// Must NEVER crash on unexpected templates—if no numeric balance can be extracted,
  /// returns [DataBalance] with `isUnparsed: true` and the unmodified [rawText].
  DataBalance parse({
    required String profileId,
    required String rawText,
    required BalanceSource source,
    DateTime? timestamp,
  });
}

/// Shared regex & unit-conversion helpers used across Nigerian carrier parsers.
class CarrierRegexHelpers {
  const CarrierRegexHelpers._();

  /// Converts a numeric volume and unit (`TB`, `GB`, `MB`, `KB`) into megabytes.
  static double toMegabytes(double value, String unit) {
    switch (unit.trim().toUpperCase()) {
      case 'TB':
        return value * 1024 * 1024;
      case 'GB':
        return value * 1024;
      case 'MB':
        return value;
      case 'KB':
        return value / 1024;
      default:
        return value;
    }
  }

  /// Parses Nigerian Naira amounts from patterns like `N1,250.50`, `NGN 450`, `₦820.50`,
  /// and `main account: N0.00`.
  static double? extractAirtimeNaira(String text) {
    final patterns = [
      RegExp(
        r'(?:main\s*(?:account\s*)?(?:airtime\s*)?bal(?:ance)?|main\s*account|airtime(?:\s*bal(?:ance)?)?)\s*(?:is|:|=)?\s*(?:NGN|N|₦)\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)',
        caseSensitive: false,
      ),
      RegExp(
        r'(?:main\s*(?:account\s*)?bal(?:ance)?)\s*(?:is|:|=)?\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)\s*(?:NGN|Naira)',
        caseSensitive: false,
      ),
      RegExp(
        r'(?:bal(?:ance)?)\s*(?:is|:)\s*(?:NGN|N|₦)\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)',
        caseSensitive: false,
      ),
    ];

    for (final regex in patterns) {
      final match = regex.firstMatch(text);
      if (match != null) {
        final raw = match.group(1)?.replaceAll(',', '');
        final value = double.tryParse(raw ?? '');
        if (value != null) return value;
      }
    }
    return null;
  }

  /// Extracts bonus/night/social/YouTube data volumes in MB.
  static double? extractBonusDataMb(String text) {
    final bonusPatterns = [
      RegExp(
        r'(?:(?:data\s+)?bonus(?:\s*data)?|youtube(?:\s*night)?|night(?:\s*(?:bonus|plan|data))?|social(?:\s*(?:bundle|data|bonus))?|awuf\s*data)\s*(?:bal(?:ance)?)?\s*(?:is|:|=)?\s*([0-9][0-9,]*(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
        caseSensitive: false,
      ),
      RegExp(
        r'\+\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)\s*(?:night|bonus|youtube|social|extra)?',
        caseSensitive: false,
      ),
      RegExp(
        r'([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)\s*(?:bonus|night\s*bonus|youtube\s*night|social\s*bonus)',
        caseSensitive: false,
      ),
    ];

    var totalBonusMb = 0.0;
    var matchedAny = false;
    final seenRanges = <(int, int)>[];

    for (final regex in bonusPatterns) {
      for (final match in regex.allMatches(text)) {
        final overlaps = seenRanges.any(
          (r) => match.start < r.$2 && match.end > r.$1,
        );
        if (overlaps) continue;
        final val = double.tryParse(match.group(1) ?? '');
        final unit = match.group(2);
        if (val != null && unit != null) {
          seenRanges.add((match.start, match.end));
          totalBonusMb += toMegabytes(val, unit);
          matchedAny = true;
        }
      }
    }

    return matchedAny ? totalBonusMb : null;
  }

  /// Extracts expiry date & raw expiry label from Nigerian telecom date formats.
  static ({DateTime? expiresAt, String? expiryLabel}) extractExpiry(
    String text,
  ) {
    final contextRegex = RegExp(
      r'(?:valid\s*(?:till|until|thru)|expir(?:es|ing|y)(?:\s*on)?|exp\.?)\s*(?::|on)?\s*(\d{1,2}[/-]\d{1,2}[/-]\d{2,4}|\d{4}[/-]\d{1,2}[/-]\d{1,2}|\d{1,2}[-\s][A-Za-z]{3,9}[-\s]\d{2,4})',
      caseSensitive: false,
    );
    final match = contextRegex.firstMatch(text);
    if (match == null) return (expiresAt: null, expiryLabel: null);

    final rawDate = match.group(1)!.trim();
    final parsed = _parseFlexibleDate(rawDate);
    return (expiresAt: parsed, expiryLabel: rawDate);
  }

  static DateTime? _parseFlexibleDate(String raw) {
    // ISO YYYY-MM-DD or YYYY/MM/DD
    final isoMatch = RegExp(r'^(\d{4})[/-](\d{1,2})[/-](\d{1,2})$').firstMatch(raw);
    if (isoMatch != null) {
      final y = int.tryParse(isoMatch.group(1)!);
      final m = int.tryParse(isoMatch.group(2)!);
      final d = int.tryParse(isoMatch.group(3)!);
      if (y != null && m != null && d != null && m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        return DateTime(y, m, d, 23, 59);
      }
    }

    // Nigerian standard DD/MM/YYYY or DD-MM-YYYY (also DD/MM/YY)
    final dmyMatch = RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{2,4})$').firstMatch(raw);
    if (dmyMatch != null) {
      final d = int.tryParse(dmyMatch.group(1)!);
      final m = int.tryParse(dmyMatch.group(2)!);
      var y = int.tryParse(dmyMatch.group(3)!);
      if (d != null && m != null && y != null && m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        if (y < 100) y += 2000;
        return DateTime(y, m, d, 23, 59);
      }
    }

    // DD MMM YYYY or DD-MMM-YYYY (e.g., 19 Jan 2027)
    final namedMatch =
        RegExp(r'^(\d{1,2})[-\s]([A-Za-z]{3,9})[-\s](\d{2,4})$').firstMatch(raw);
    if (namedMatch != null) {
      final d = int.tryParse(namedMatch.group(1)!);
      final monthName = namedMatch.group(2)!.toLowerCase().substring(0, 3);
      var y = int.tryParse(namedMatch.group(3)!);
      const months = {
        'jan': 1,
        'feb': 2,
        'mar': 3,
        'apr': 4,
        'may': 5,
        'jun': 6,
        'jul': 7,
        'aug': 8,
        'sep': 9,
        'oct': 10,
        'nov': 11,
        'dec': 12,
      };
      final m = months[monthName];
      if (d != null && m != null && y != null) {
        if (y < 100) y += 2000;
        return DateTime(y, m, d, 23, 59);
      }
    }

    return null;
  }

  static final _bonusKeywordRegex = RegExp(
    r'\b(?:bonus|youtube|night|social|tiktok|instagram|whatsapp|facebook|awuf|pulse\s*points?|free\s*data)\b',
    caseSensitive: false,
  );

  static final _volumeRegex = RegExp(
    r'(?<!\w)([0-9][0-9,]*(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)\b',
    caseSensitive: false,
  );

  static final _defaultDataContextRegex = RegExp(
    r'data|bal|bundle|plan|offer|broadband|mifi|router|hynet|sme|gifting|gifted|monthly|weekly|daily|remaining|left|valid|expir|bonus|night|youtube|social|volume|available|rollover|smarttrybe|binge|mega|campus|booster|my-g|macro|moreblaze|morecliq|easyblaze|unified|smiledata|smilelite|anytime|bumpavalue|bigga',
    caseSensitive: false,
  );

  /// Clause-aware multi-bundle extractor shared by all Nigerian carrier parsers.
  ///
  /// Splits multi-line / semicolon / comma-separated carrier replies, prevents
  /// double-counting plan tier names (e.g., `60GB Monthly Broadband Plan: 58.40GB`),
  /// sums all distinct non-bonus data bundles into `mainMb`, and sums all
  /// bonus/night/social allocations into `bonusMb`.
  static ({double? mainMb, double? bonusMb}) extractMultiBundleData(
    String text, {
    RegExp? extraContextKeywords,
  }) {
    final clauses = _splitClauses(text);

    var mainTotalMb = 0.0;
    var foundMain = false;
    var bonusTotalMb = 0.0;
    var foundBonus = false;

    for (final rawClause in clauses) {
      final clause = rawClause.trim();
      if (clause.isEmpty || !_volumeRegex.hasMatch(clause)) continue;

      final subParts = clause.split(RegExp(r'\s*\+\s*'));
      for (var i = 0; i < subParts.length; i++) {
        final part = subParts[i].trim();
        if (part.isEmpty || !_volumeRegex.hasMatch(part)) continue;

        final isPlusBonus = i > 0 && _bonusKeywordRegex.hasMatch(part);
        final extracted = _extractSingleBundlePart(
          part,
          forceBonus: isPlusBonus,
          extraContextKeywords: extraContextKeywords,
        );
        if (extracted.mainMb != null) {
          mainTotalMb += extracted.mainMb!;
          foundMain = true;
        }
        if (extracted.bonusMb != null) {
          bonusTotalMb += extracted.bonusMb!;
          foundBonus = true;
        }
      }
    }

    return (
      mainMb: foundMain ? mainTotalMb : extractGenericMainDataMb(text),
      bonusMb: foundBonus ? bonusTotalMb : extractBonusDataMb(text),
    );
  }

  static ({double? mainMb, double? bonusMb}) _extractSingleBundlePart(
    String part, {
    required bool forceBonus,
    RegExp? extraContextKeywords,
  }) {
    // `Label: Value` or `Label = Value` — take volume ONLY from the value side.
    final colonMatch = RegExp(
      r'^(.*?)\s*[:=]\s*([^:=]*?(?:[0-9][0-9,]*(?:\.[0-9]+)?)\s*(?:TB|GB|MB|KB).*)$',
      caseSensitive: false,
    ).firstMatch(part);

    if (colonMatch != null) {
      final label = colonMatch.group(1)!.trim();
      final valueSide = colonMatch.group(2)!.trim();
      final volMatch = _volumeRegex.firstMatch(valueSide);
      if (volMatch != null) {
        final mb = _matchToMb(volMatch);
        if (mb != null) {
          final isBonus = forceBonus ||
              _bonusKeywordRegex.hasMatch(label) ||
              _bonusKeywordRegex.hasMatch(valueSide);
          return isBonus
              ? (mainMb: null, bonusMb: mb)
              : (mainMb: mb, bonusMb: null);
        }
      }
    }

    final volMatch = _volumeRegex.firstMatch(part);
    if (volMatch == null) return (mainMb: null, bonusMb: null);

    final looksLikeDataContext = forceBonus ||
        _defaultDataContextRegex.hasMatch(part) ||
        (extraContextKeywords?.hasMatch(part) ?? false);
    if (!looksLikeDataContext) return (mainMb: null, bonusMb: null);

    final mb = _matchToMb(volMatch);
    if (mb == null) return (mainMb: null, bonusMb: null);

    final isBonus = forceBonus || _bonusKeywordRegex.hasMatch(part);
    return isBonus
        ? (mainMb: null, bonusMb: mb)
        : (mainMb: mb, bonusMb: null);
  }

  static List<String> _splitClauses(String text) {
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final primarySplits =
        normalized.split(RegExp(r'\n+|;\s*|\.\s+(?=[A-Za-z0-9])'));
    final intermediate = <String>[];
    for (final segment in primarySplits) {
      if (segment.contains(',') && _volumeRegex.allMatches(segment).length > 1) {
        intermediate.addAll(segment.split(RegExp(r',\s*')));
      } else {
        intermediate.add(segment);
      }
    }
    // Also split space-separated inline `Label: Value` pairs on a single line
    // (e.g. "SmartTRYBE: 2.5GB Night Plan: 1.0GB exp 15 Feb 2027.")
    final inlinePairSplit = RegExp(
      r'(?<=(?:TB|GB|MB|KB))\s+(?=[A-Za-z0-9][A-Za-z0-9\s/\-]{0,32}[:=])',
      caseSensitive: false,
    );
    final result = <String>[];
    for (final seg in intermediate) {
      if (_volumeRegex.allMatches(seg).length > 1) {
        result.addAll(seg.split(inlinePairSplit));
      } else {
        result.add(seg);
      }
    }
    return result;
  }

  static double? _matchToMb(RegExpMatch match) {
    final rawNum = match.group(1)?.replaceAll(',', '');
    final val = double.tryParse(rawNum ?? '');
    final unit = match.group(2);
    if (val == null || unit == null) return null;
    return toMegabytes(val, unit);
  }

  /// Extracts a generic primary data balance volume when carrier-specific label didn't match.
  static double? extractGenericMainDataMb(String text) {
    final labeled = RegExp(
      r'(?:data\s*bal(?:ance)?|main\s*data|active\s*data|remaining\s*data|bundle\s*bal(?:ance)?)\s*(?:is|:|=)?\s*([0-9]+(?:\.[0-9]+)?)\s*(TB|GB|MB|KB)',
      caseSensitive: false,
    ).firstMatch(text);
    if (labeled != null) {
      final val = double.tryParse(labeled.group(1) ?? '');
      final unit = labeled.group(2);
      if (val != null && unit != null) return toMegabytes(val, unit);
    }
    return null;
  }
}

/// Fallback parser used when carrier is unknown.
class GenericCarrierParser extends CarrierBalanceParser {
  @override
  CarrierType get carrier => CarrierType.unknown;

  @override
  bool matchesSender(String sender) {
    final s = sender.trim().toLowerCase();
    return s == '323' || s == '312' || s == '131' || s == '141' || s == '127';
  }

  @override
  DataBalance parse({
    required String profileId,
    required String rawText,
    required BalanceSource source,
    DateTime? timestamp,
  }) {
    final bundles = CarrierRegexHelpers.extractMultiBundleData(rawText);
    final mainMb = bundles.mainMb;
    final bonusMb = bundles.bonusMb;
    final airtime = CarrierRegexHelpers.extractAirtimeNaira(rawText);
    final expiry = CarrierRegexHelpers.extractExpiry(rawText);
    final unparsed = mainMb == null && bonusMb == null && airtime == null;

    return DataBalance(
      profileId: profileId,
      carrier: CarrierType.unknown,
      mainDataMb: mainMb,
      bonusDataMb: bonusMb,
      airtimeNaira: airtime,
      expiresAt: expiry.expiresAt,
      expiryLabel: expiry.expiryLabel,
      rawText: rawText.trim(),
      source: source,
      syncedAt: timestamp ?? DateTime.now(),
      isUnparsed: unparsed,
    );
  }
}

/// Extensible strategy registry mapping Nigerian carriers to their parsers (NFR-05).
class CarrierParserRegistry {
  CarrierParserRegistry({List<CarrierBalanceParser>? parsers})
      : _parsers = {
          for (final p in (parsers ??
              [
                MtnParser(),
                AirtelParser(),
                GloParser(),
                NineMobileParser(),
                SpectranetParser(),
                SmileParser(),
              ]))
            p.carrier: p,
        };

  final Map<CarrierType, CarrierBalanceParser> _parsers;
  final GenericCarrierParser _fallback = GenericCarrierParser();

  CarrierBalanceParser parserFor(CarrierType carrier) {
    return _parsers[carrier] ?? _fallback;
  }

  List<CarrierBalanceParser> get allParsers => List.unmodifiable(_parsers.values);
}
