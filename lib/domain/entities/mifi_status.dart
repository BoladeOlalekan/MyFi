import 'battery_info.dart';
import 'signal_info.dart';

/// Complete real-time telemetry snapshot fetched from a MiFi router.
class MiFiStatus {
  const MiFiStatus({
    required this.battery,
    required this.signal,
    required this.connectedClientsCount,
    required this.sessionDownloadBytes,
    required this.sessionUploadBytes,
    this.totalDownloadBytes = 0,
    this.totalUploadBytes = 0,
    this.connectionDurationSeconds = 0,
    this.gatewayIp,
    this.deviceModel,
    required this.fetchedAt,
  });

  final BatteryInfo battery;
  final SignalInfo signal;
  final int connectedClientsCount;
  final int sessionDownloadBytes;
  final int sessionUploadBytes;
  final int totalDownloadBytes;
  final int totalUploadBytes;
  final int connectionDurationSeconds;
  final String? gatewayIp;
  final String? deviceModel;
  final DateTime fetchedAt;

  int get sessionTotalBytes => sessionDownloadBytes + sessionUploadBytes;
  int get lifetimeTotalBytes => totalDownloadBytes + totalUploadBytes;

  MiFiStatus copyWith({
    BatteryInfo? battery,
    SignalInfo? signal,
    int? connectedClientsCount,
    int? sessionDownloadBytes,
    int? sessionUploadBytes,
    int? totalDownloadBytes,
    int? totalUploadBytes,
    int? connectionDurationSeconds,
    String? gatewayIp,
    String? deviceModel,
    DateTime? fetchedAt,
  }) {
    return MiFiStatus(
      battery: battery ?? this.battery,
      signal: signal ?? this.signal,
      connectedClientsCount:
          connectedClientsCount ?? this.connectedClientsCount,
      sessionDownloadBytes: sessionDownloadBytes ?? this.sessionDownloadBytes,
      sessionUploadBytes: sessionUploadBytes ?? this.sessionUploadBytes,
      totalDownloadBytes: totalDownloadBytes ?? this.totalDownloadBytes,
      totalUploadBytes: totalUploadBytes ?? this.totalUploadBytes,
      connectionDurationSeconds:
          connectionDurationSeconds ?? this.connectionDurationSeconds,
      gatewayIp: gatewayIp ?? this.gatewayIp,
      deviceModel: deviceModel ?? this.deviceModel,
      fetchedAt: fetchedAt ?? this.fetchedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'battery': battery.toJson(),
        'signal': signal.toJson(),
        'connectedClientsCount': connectedClientsCount,
        'sessionDownloadBytes': sessionDownloadBytes,
        'sessionUploadBytes': sessionUploadBytes,
        'totalDownloadBytes': totalDownloadBytes,
        'totalUploadBytes': totalUploadBytes,
        'connectionDurationSeconds': connectionDurationSeconds,
        'gatewayIp': gatewayIp,
        'deviceModel': deviceModel,
        'fetchedAt': fetchedAt.toIso8601String(),
      };

  factory MiFiStatus.fromJson(Map<String, dynamic> json) {
    return MiFiStatus(
      battery: BatteryInfo.fromJson(
        Map<String, dynamic>.from(json['battery'] as Map),
      ),
      signal: SignalInfo.fromJson(
        Map<String, dynamic>.from(json['signal'] as Map),
      ),
      connectedClientsCount:
          (json['connectedClientsCount'] as num?)?.toInt() ?? 0,
      sessionDownloadBytes:
          (json['sessionDownloadBytes'] as num?)?.toInt() ?? 0,
      sessionUploadBytes: (json['sessionUploadBytes'] as num?)?.toInt() ?? 0,
      totalDownloadBytes: (json['totalDownloadBytes'] as num?)?.toInt() ?? 0,
      totalUploadBytes: (json['totalUploadBytes'] as num?)?.toInt() ?? 0,
      connectionDurationSeconds:
          (json['connectionDurationSeconds'] as num?)?.toInt() ?? 0,
      gatewayIp: json['gatewayIp'] as String?,
      deviceModel: json['deviceModel'] as String?,
      fetchedAt: DateTime.tryParse(json['fetchedAt'] as String? ?? '') ??
          DateTime.now(),
    );
  }
}
