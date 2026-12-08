import '../../core/constants/carrier_constants.dart';

/// Supported MiFi hardware driver families.
enum MiFiDriverType {
  huaweiHiLink,
  zte,
  tozedZlt,
  alcatelLinkZone,
  tpLink,
  boosteven,
  dLink;

  String get displayName => switch (this) {
        MiFiDriverType.huaweiHiLink => 'Huawei HiLink',
        MiFiDriverType.zte => 'ZTE Mobile WiFi',
        MiFiDriverType.tozedZlt => 'Tozed ZLT',
        MiFiDriverType.alcatelLinkZone => 'Alcatel / TCL LinkZone',
        MiFiDriverType.tpLink => 'TP-Link Mobile WiFi',
        MiFiDriverType.boosteven => 'Boosteven / M028T',
        MiFiDriverType.dLink => 'D-Link Mobile WiFi',
      };

  static MiFiDriverType fromStorageKey(String? key) {
    return MiFiDriverType.values.firstWhere(
      (d) => d.name == key,
      orElse: () => MiFiDriverType.huaweiHiLink,
    );
  }
}

/// Saved MiFi router configuration profile.
///
/// Supports multi-MiFi profile switching (FR-08) when the Android device
/// changes Wi-Fi SSIDs, manual gateway IP overrides, and carrier overrides.
class MiFiProfile {
  const MiFiProfile({
    required this.id,
    required this.name,
    required this.ssid,
    required this.gatewayIp,
    required this.driverType,
    this.carrier = CarrierType.unknown,
    this.carrierManualOverride = false,
    this.username = 'admin',
    this.hasCredentials = false,
    this.deviceModel,
    required this.createdAt,
    this.lastConnectedAt,
  });

  final String id;
  final String name;
  final String ssid;
  final String gatewayIp;
  final MiFiDriverType driverType;
  final CarrierType carrier;
  final bool carrierManualOverride;
  final String username;
  final bool hasCredentials;
  final String? deviceModel;
  final DateTime createdAt;
  final DateTime? lastConnectedAt;

  MiFiProfile copyWith({
    String? id,
    String? name,
    String? ssid,
    String? gatewayIp,
    MiFiDriverType? driverType,
    CarrierType? carrier,
    bool? carrierManualOverride,
    String? username,
    bool? hasCredentials,
    String? deviceModel,
    DateTime? createdAt,
    DateTime? lastConnectedAt,
  }) {
    return MiFiProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      ssid: ssid ?? this.ssid,
      gatewayIp: gatewayIp ?? this.gatewayIp,
      driverType: driverType ?? this.driverType,
      carrier: carrier ?? this.carrier,
      carrierManualOverride:
          carrierManualOverride ?? this.carrierManualOverride,
      username: username ?? this.username,
      hasCredentials: hasCredentials ?? this.hasCredentials,
      deviceModel: deviceModel ?? this.deviceModel,
      createdAt: createdAt ?? this.createdAt,
      lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
    );
  }

  Map<String, dynamic> toDbMap() => {
        'id': id,
        'name': name,
        'ssid': ssid,
        'gateway_ip': gatewayIp,
        'driver_type': driverType.name,
        'carrier': carrier.name,
        'carrier_manual_override': carrierManualOverride ? 1 : 0,
        'username': username,
        'has_credentials': hasCredentials ? 1 : 0,
        'is_mock': 0,
        'device_model': deviceModel,
        'created_at': createdAt.toIso8601String(),
        'last_connected_at': lastConnectedAt?.toIso8601String(),
      };

  factory MiFiProfile.fromDbMap(Map<String, dynamic> map) {
    return MiFiProfile(
      id: map['id'] as String? ?? '',
      name: map['name'] as String? ?? 'My MiFi',
      ssid: map['ssid'] as String? ?? '',
      gatewayIp: map['gateway_ip'] as String? ?? '',
      driverType: MiFiDriverType.fromStorageKey(map['driver_type'] as String?),
      carrier: CarrierType.fromStorageKey(map['carrier'] as String?),
      carrierManualOverride: (map['carrier_manual_override'] as int? ?? 0) == 1,
      username: map['username'] as String? ?? 'admin',
      hasCredentials: (map['has_credentials'] as int? ?? 0) == 1,
      deviceModel: map['device_model'] as String?,
      createdAt: DateTime.tryParse(map['created_at'] as String? ?? '') ??
          DateTime.now(),
      lastConnectedAt:
          DateTime.tryParse(map['last_connected_at'] as String? ?? ''),
    );
  }
}
