/// Telemetry, byte, currency, timestamp, UCS-2, and redaction formatters.
library;

class TelemetryFormatters {
  const TelemetryFormatters._();

  /// Formats raw byte counts cleanly (e.g. `412 MB`, `2.48 GB`, `820 KB`).
  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const kb = 1024.0;
    const mb = kb * 1024.0;
    const gb = mb * 1024.0;
    const tb = gb * 1024.0;

    if (bytes >= tb) return '${(bytes / tb).toStringAsFixed(2)} TB';
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
    if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  /// Formats carrier data balance stored in megabytes (e.g. `12.4 GB`, `450 MB`).
  static String formatDataMb(double megabytes) {
    if (megabytes <= 0) return '0 MB';
    if (megabytes >= 1024) {
      final gb = megabytes / 1024.0;
      return '${gb >= 100 ? gb.toStringAsFixed(1) : gb.toStringAsFixed(2)} GB';
    }
    if (megabytes >= 10) {
      return '${megabytes.toStringAsFixed(0)} MB';
    }
    return '${megabytes.toStringAsFixed(1)} MB';
  }

  /// Formats Nigerian Naira currency with thousands separators (e.g. `₦1,250.50`).
  static String formatNaira(double amount) {
    final negative = amount < 0;
    final abs = amount.abs();
    final parts = abs.toStringAsFixed(2).split('.');
    final intPart = parts[0];
    final decPart = parts[1];

    final buffer = StringBuffer();
    for (var i = 0; i < intPart.length; i++) {
      final remaining = intPart.length - i;
      if (i > 0 && remaining % 3 == 0) {
        buffer.write(',');
      }
      buffer.write(intPart[i]);
    }
    return '${negative ? '-' : ''}₦$buffer.$decPart';
  }

  /// Concise relative timestamp (e.g. `Just now`, `Updated 4m ago`, `2h ago`).
  static String formatRelativeTime(DateTime timestamp, {DateTime? now}) {
    final reference = now ?? DateTime.now();
    final diff = reference.difference(timestamp);
    if (diff.isNegative || diff.inSeconds < 45) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${diff.inDays}d ago';
  }

  /// Formats estimated battery runtime (e.g. `~5h 20m left`, `~45m left`).
  static String formatEstimatedRuntime(Duration duration) {
    if (duration.inMinutes <= 0) return '<1m';
    final hours = duration.inHours;
    final mins = duration.inMinutes % 60;
    if (hours == 0) return '~${mins}m';
    if (mins == 0) return '~${hours}h';
    return '~${hours}h ${mins}m';
  }

  /// Decodes ZTE's uppercase UTF-16BE / UCS-2 hex-encoded SMS strings.
  ///
  /// Example: `"00480069"` -> `"Hi"`.
  /// If [input] is not valid 4-hex-digit UCS-2 chunks, returns [input] unmodified.
  static String decodeUcs2Hex(String input) {
    final cleaned = input.trim();
    if (cleaned.isEmpty || cleaned.length % 4 != 0) return input;
    final hexPattern = RegExp(r'^[0-9a-fA-F]+$');
    if (!hexPattern.hasMatch(cleaned)) return input;

    final codeUnits = <int>[];
    for (var i = 0; i < cleaned.length; i += 4) {
      final chunk = cleaned.substring(i, i + 4);
      final unit = int.tryParse(chunk, radix: 16);
      if (unit == null) return input;
      if (unit != 0) {
        codeUnits.add(unit);
      }
    }
    if (codeUnits.isEmpty) return '';
    return String.fromCharCodes(codeUnits);
  }

  /// Encodes a plain string into ZTE UCS-2 uppercase hex format (for SMS sending).
  static String encodeUcs2Hex(String text) {
    final buffer = StringBuffer();
    for (final unit in text.codeUnits) {
      buffer.write(unit.toRadixString(16).toUpperCase().padLeft(4, '0'));
    }
    return buffer.toString();
  }

  /// Strips sensitive tokens, cookies, and password XML/JSON fields from diagnostic logs.
  static String redactSensitiveText(String raw) {
    var output = raw;
    // Redact Huawei XML fields
    output = output.replaceAllMapped(
      RegExp(
        r'(<(?:Password|SesInfo|TokInfo|SessionID|token)>)(.*?)(</(?:Password|SesInfo|TokInfo|SessionID|token)>)',
        caseSensitive: false,
        dotAll: true,
      ),
      (m) => '${m[1]}[REDACTED]${m[3]}',
    );
    // Redact headers / query / JSON keys
    output = output.replaceAllMapped(
      RegExp(
        r'((?:__RequestVerificationToken|Cookie|Set-Cookie|password|Password|token|SesInfo|TokInfo|LD|RD)\s*[:=]\s*"?)([^",\r\n&;]+)',
        caseSensitive: false,
      ),
      (m) => '${m[1]}[REDACTED]',
    );
    return output;
  }

  /// Strips surrounding quotes Android sometimes adds around Wi-Fi SSIDs.
  static String cleanSsid(String? rawSsid) {
    if (rawSsid == null) return '';
    var cleaned = rawSsid.trim();
    if (cleaned.length >= 2 &&
        cleaned.startsWith('"') &&
        cleaned.endsWith('"')) {
      cleaned = cleaned.substring(1, cleaned.length - 1);
    }
    if (cleaned == '<unknown ssid>') return '';
    return cleaned;
  }
}
