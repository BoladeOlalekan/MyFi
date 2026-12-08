import '../../core/utils/formatters.dart';

enum DiagnosticSeverity { info, success, warning, error }

/// Redacted diagnostic log entry for firmware troubleshooting (FR-10).
class DiagnosticEntry {
  DiagnosticEntry({
    this.id,
    required this.timestamp,
    required this.category,
    required String message,
    String? payloadSnippet,
    this.severity = DiagnosticSeverity.info,
  })  : message = TelemetryFormatters.redactSensitiveText(message),
        payloadSnippet = payloadSnippet == null
            ? null
            : TelemetryFormatters.redactSensitiveText(payloadSnippet);

  final int? id;
  final DateTime timestamp;
  final String category;
  final String message;
  final String? payloadSnippet;
  final DiagnosticSeverity severity;

  Map<String, dynamic> toDbMap() => {
        if (id != null) 'id': id,
        'timestamp': timestamp.toIso8601String(),
        'category': category,
        'message': message,
        'payload_snippet': payloadSnippet,
        'severity': severity.name,
      };

  factory DiagnosticEntry.fromDbMap(Map<String, dynamic> map) {
    return DiagnosticEntry(
      id: map['id'] as int?,
      timestamp: DateTime.tryParse(map['timestamp'] as String? ?? '') ??
          DateTime.now(),
      category: map['category'] as String? ?? 'general',
      message: map['message'] as String? ?? '',
      payloadSnippet: map['payload_snippet'] as String?,
      severity: DiagnosticSeverity.values.firstWhere(
        (s) => s.name == map['severity'],
        orElse: () => DiagnosticSeverity.info,
      ),
    );
  }

  Map<String, dynamic> toExportJson() => {
        'timestamp': timestamp.toIso8601String(),
        'category': category,
        'severity': severity.name,
        'message': TelemetryFormatters.redactSensitiveText(message),
        if (payloadSnippet != null)
          'payload': TelemetryFormatters.redactSensitiveText(payloadSnippet!),
      };
}
