import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Snapshot of Android runtime permissions required by MyFi.
class AppPermissionsSnapshot {
  const AppPermissionsSnapshot({
    this.locationGranted = false,
    this.notificationGranted = false,
    this.batteryOptimizationIgnored = false,
    this.locationPermanentlyDenied = false,
    this.notificationPermanentlyDenied = false,
  });

  final bool locationGranted;
  final bool notificationGranted;
  final bool batteryOptimizationIgnored;
  final bool locationPermanentlyDenied;
  final bool notificationPermanentlyDenied;

  bool get allEssentialGranted => locationGranted && notificationGranted;
  bool get hasPermanentlyDenied =>
      locationPermanentlyDenied || notificationPermanentlyDenied;
}

/// Manages Android runtime permissions with first-launch persistence.
class PermissionService {
  static const _kPromptCompletedKey = 'myfi_first_launch_permissions_prompted';

  bool get isSupportedPlatform => !kIsWeb && Platform.isAndroid;

  Future<AppPermissionsSnapshot> checkAll() async {
    if (!isSupportedPlatform) {
      return const AppPermissionsSnapshot(
        locationGranted: true,
        notificationGranted: true,
        batteryOptimizationIgnored: true,
      );
    }

    try {
      final loc = await Permission.locationWhenInUse.status;
      final notif = await Permission.notification.status;
      final battery = await Permission.ignoreBatteryOptimizations.status;

      return AppPermissionsSnapshot(
        locationGranted: loc.isGranted,
        notificationGranted: notif.isGranted,
        batteryOptimizationIgnored: battery.isGranted,
        locationPermanentlyDenied: loc.isPermanentlyDenied,
        notificationPermanentlyDenied: notif.isPermanentlyDenied,
      );
    } catch (_) {
      return const AppPermissionsSnapshot();
    }
  }

  /// Requests Android runtime permissions sequentially using native OS dialogs.
  Future<AppPermissionsSnapshot> requestAll({
    bool includeBatteryOptimization = true,
  }) async {
    if (!isSupportedPlatform) return checkAll();

    try {
      if (!(await Permission.locationWhenInUse.isGranted)) {
        await Permission.locationWhenInUse.request();
      }
      if (!(await Permission.notification.isGranted)) {
        await Permission.notification.request();
      }
      if (includeBatteryOptimization &&
          !(await Permission.ignoreBatteryOptimizations.isGranted)) {
        await Permission.ignoreBatteryOptimizations.request();
      }
    } catch (_) {}

    await markFirstLaunchPromptCompleted();
    return checkAll();
  }

  Future<bool> shouldAutoPromptOnLaunch() async {
    if (!isSupportedPlatform) return false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final alreadyPrompted = prefs.getBool(_kPromptCompletedKey) ?? false;
      if (alreadyPrompted) return false;
      final status = await checkAll();
      return !status.allEssentialGranted;
    } catch (_) {
      return false;
    }
  }

  Future<void> markFirstLaunchPromptCompleted() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kPromptCompletedKey, true);
    } catch (_) {}
  }

  Future<void> openSystemAppSettings() async {
    if (!isSupportedPlatform) return;
    try {
      await openAppSettings();
    } catch (_) {}
  }
}
