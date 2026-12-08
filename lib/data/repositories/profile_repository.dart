import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import '../../core/constants/network_constants.dart';
import '../../domain/entities/alert_settings.dart';
import '../../domain/entities/mifi_profile.dart';
import 'local_database.dart';

/// Persists saved [MiFiProfile] records in SQLite and user preferences in SharedPreferences.
class ProfileRepository {
  ProfileRepository({
    required LocalDatabase localDatabase,
    SharedPreferences? sharedPreferences,
  })  : _localDatabase = localDatabase,
        _prefs = sharedPreferences;

  final LocalDatabase _localDatabase;
  SharedPreferences? _prefs;

  static const _kActiveProfileId = 'active_profile_id';
  static const _kPollingInterval = 'polling_interval_seconds';
  static const _kLowBatteryWarn = 'low_battery_warning_threshold';
  static const _kLowBatteryCrit = 'critical_battery_threshold';
  static const _kFullChargeAlert = 'full_charge_alert_enabled';
  static const _kLowBatteryAlerts = 'low_battery_alerts_enabled';
  static const _kLowDataAlert = 'low_data_alert_enabled';
  static const _kLowDataThresholdMb = 'low_data_threshold_mb';
  static const _kBgMonitoring = 'background_monitoring_enabled';
  static const _kDarkMode = 'dark_mode_preferred';
  static const _kSystemTheme = 'use_system_theme';

  Future<SharedPreferences> get _preferences async =>
      _prefs ??= await SharedPreferences.getInstance();

  Future<List<MiFiProfile>> getAllProfiles() async {
    final db = await _localDatabase.database;
    // Purge any legacy demo/mock profiles left from earlier builds
    await db.delete(
      'mifi_profiles',
      where: "is_mock = 1 OR driver_type = 'mock'",
    );
    final rows = await db.query(
      'mifi_profiles',
      orderBy: 'last_connected_at DESC, created_at DESC',
    );
    return rows.map(MiFiProfile.fromDbMap).toList();
  }

  Future<MiFiProfile?> getProfileById(String id) async {
    final db = await _localDatabase.database;
    final rows = await db.query(
      'mifi_profiles',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return MiFiProfile.fromDbMap(rows.first);
  }

  Future<MiFiProfile?> findProfileBySsid(String ssid) async {
    if (ssid.trim().isEmpty) return null;
    final db = await _localDatabase.database;
    final rows = await db.query(
      'mifi_profiles',
      where: 'LOWER(ssid) = LOWER(?)',
      whereArgs: [ssid.trim()],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return MiFiProfile.fromDbMap(rows.first);
  }

  Future<void> saveProfile(MiFiProfile profile) async {
    final db = await _localDatabase.database;
    await db.insert(
      'mifi_profiles',
      profile.toDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> deleteProfile(String profileId) async {
    final db = await _localDatabase.database;
    await db.delete('mifi_profiles', where: 'id = ?', whereArgs: [profileId]);
    await db.delete(
      'balance_history',
      where: 'profile_id = ?',
      whereArgs: [profileId],
    );

    final prefs = await _preferences;
    if (prefs.getString(_kActiveProfileId) == profileId) {
      await prefs.remove(_kActiveProfileId);
    }
  }

  Future<String?> getActiveProfileId() async {
    final prefs = await _preferences;
    return prefs.getString(_kActiveProfileId);
  }

  Future<void> setActiveProfileId(String? profileId) async {
    final prefs = await _preferences;
    if (profileId == null) {
      await prefs.remove(_kActiveProfileId);
    } else {
      await prefs.setString(_kActiveProfileId, profileId);
    }
  }

  Future<AppPreferences> loadPreferences() async {
    final prefs = await _preferences;
    return AppPreferences(
      pollingIntervalSeconds: prefs.getInt(_kPollingInterval) ??
          NetworkConstants.defaultPollingIntervalSeconds,
      lowBatteryWarningThreshold: prefs.getInt(_kLowBatteryWarn) ?? 20,
      criticalBatteryThreshold: prefs.getInt(_kLowBatteryCrit) ?? 10,
      fullChargeAlertEnabled: prefs.getBool(_kFullChargeAlert) ?? true,
      lowBatteryAlertsEnabled: prefs.getBool(_kLowBatteryAlerts) ?? true,
      lowDataAlertEnabled: prefs.getBool(_kLowDataAlert) ?? true,
      lowDataThresholdMb: prefs.getDouble(_kLowDataThresholdMb) ?? 500,
      backgroundMonitoringEnabled: prefs.getBool(_kBgMonitoring) ?? true,
      darkModePreferred: prefs.getBool(_kDarkMode) ?? true,
      useSystemTheme: prefs.getBool(_kSystemTheme) ?? false,
    );
  }

  Future<void> savePreferences(AppPreferences settings) async {
    final prefs = await _preferences;
    await prefs.setInt(_kPollingInterval, settings.pollingIntervalSeconds);
    await prefs.setInt(_kLowBatteryWarn, settings.lowBatteryWarningThreshold);
    await prefs.setInt(_kLowBatteryCrit, settings.criticalBatteryThreshold);
    await prefs.setBool(_kFullChargeAlert, settings.fullChargeAlertEnabled);
    await prefs.setBool(_kLowBatteryAlerts, settings.lowBatteryAlertsEnabled);
    await prefs.setBool(_kLowDataAlert, settings.lowDataAlertEnabled);
    await prefs.setDouble(_kLowDataThresholdMb, settings.lowDataThresholdMb);
    await prefs.setBool(_kBgMonitoring, settings.backgroundMonitoringEnabled);
    await prefs.setBool(_kDarkMode, settings.darkModePreferred);
    await prefs.setBool(_kSystemTheme, settings.useSystemTheme);
  }
}
