/// A Wi-Fi device currently connected to the MiFi hotspot.
class ConnectedClient {
  const ConnectedClient({
    required this.macAddress,
    this.hostName,
    this.ipAddress,
    this.connectedDurationSeconds,
    this.isCurrentDevice = false,
  });

  final String macAddress;
  final String? hostName;
  final String? ipAddress;
  final int? connectedDurationSeconds;
  final bool isCurrentDevice;

  String get displayName {
    final trimmed = hostName?.trim();
    if (trimmed != null && trimmed.isNotEmpty && trimmed != '*') {
      return trimmed;
    }
    return ipAddress ?? macAddress;
  }

  Map<String, dynamic> toJson() => {
        'macAddress': macAddress,
        'hostName': hostName,
        'ipAddress': ipAddress,
        'connectedDurationSeconds': connectedDurationSeconds,
        'isCurrentDevice': isCurrentDevice,
      };

  factory ConnectedClient.fromJson(Map<String, dynamic> json) {
    return ConnectedClient(
      macAddress: json['macAddress'] as String? ?? '',
      hostName: json['hostName'] as String?,
      ipAddress: json['ipAddress'] as String?,
      connectedDurationSeconds:
          (json['connectedDurationSeconds'] as num?)?.toInt(),
      isCurrentDevice: json['isCurrentDevice'] as bool? ?? false,
    );
  }
}
