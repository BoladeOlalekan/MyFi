import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../core/constants/carrier_constants.dart';
import '../../../core/constants/network_constants.dart';
import '../../../domain/entities/mifi_credentials.dart';
import '../../../domain/entities/mifi_profile.dart';
import '../../providers/app_providers.dart';
import '../../theme/app_theme.dart';
import '../../widgets/permission_primer_sheet.dart';
import '../../widgets/telemetry_widgets.dart';

/// Settings screen: Threshold Alerts (FR-05), Multi-MiFi Profiles (FR-08),
/// Polling Interval (NFR-02), Theme, Permissions, and Diagnostics link (FR-10).
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = ShadTheme.of(context).colorScheme;
    final prefs = ref.watch(appPreferencesProvider);
    final prefsNotifier = ref.read(appPreferencesProvider.notifier);
    final state = ref.watch(mifiControllerProvider);
    final profile = state.activeProfile;

    final themeSelection = prefs.useSystemTheme
        ? 'system'
        : (prefs.darkModePreferred ? 'dark' : 'light');

    return Scaffold(
      backgroundColor: cs.background,
      body: SafeArea(
        bottom: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            AppTokens.screenPaddingH,
            AppTokens.space16,
            AppTokens.screenPaddingH,
            MediaQuery.paddingOf(context).bottom + 84,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Settings', style: AppTypography.screenTitle(context)),
              const SizedBox(height: AppTokens.space16),

              // Active Profile Section
              if (profile != null) ...[
                _SectionHeader(title: 'ACTIVE MIFI PROFILE'),
                ShadCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppTokens.space16,
                    vertical: AppTokens.space12,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          CarrierDot(carrier: state.effectiveCarrier),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  profile.name,
                                  style: AppTypography.ui(
                                    size: 14.5,
                                    weight: FontWeight.w600,
                                    color: cs.foreground,
                                  ),
                                ),
                                Text(
                                  '${profile.driverType.displayName} • ${profile.gatewayIp}',
                                  style: AppTypography.mono(
                                    size: 11.5,
                                    color: cs.mutedForeground,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          ShadBadge.outline(
                            child: Text(
                              profile.hasCredentials
                                  ? 'Full Access'
                                  : 'Read-Only',
                              style: AppTypography.mono(
                                size: 10.5,
                                color: cs.mutedForeground,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppTokens.space12),
                      const ShadSeparator.horizontal(),
                      const SizedBox(height: AppTokens.space12),
                      _SettingControlRow(
                        label: 'Carrier Parser',
                        sublabel: 'Auto-detected from SIM PLMN or manual override',
                        control: SizedBox(
                          width: 126,
                          child: ShadSelect<String>(
                            initialValue: profile.carrierManualOverride
                                ? profile.carrier.name
                                : 'auto',
                            selectedOptionBuilder: (ctx, val) => Text(
                              val == 'auto'
                                  ? 'Auto'
                                  : CarrierType.fromStorageKey(val).displayName,
                              style: AppTypography.ui(
                                size: 13,
                                color: cs.foreground,
                              ),
                            ),
                            options: const [
                              ShadOption<String>(
                                value: 'auto',
                                child: Text('Auto'),
                              ),
                              ShadOption<String>(
                                value: 'mtn',
                                child: Text('MTN'),
                              ),
                              ShadOption<String>(
                                value: 'airtel',
                                child: Text('Airtel'),
                              ),
                              ShadOption<String>(
                                value: 'glo',
                                child: Text('Glo'),
                              ),
                              ShadOption<String>(
                                value: 'nineMobile',
                                child: Text('9mobile'),
                              ),
                              ShadOption<String>(
                                value: 'spectranet',
                                child: Text('Spectranet'),
                              ),
                              ShadOption<String>(
                                value: 'smile',
                                child: Text('Smile'),
                              ),
                            ],
                            onChanged: (val) {
                              FocusManager.instance.primaryFocus?.unfocus();
                              if (val == null) return;
                              final isAuto = val == 'auto';
                              final nextCarrier = isAuto
                                  ? (state.status?.signal.detectedCarrier ??
                                      profile.carrier)
                                  : CarrierType.fromStorageKey(val);
                              ref
                                  .read(mifiControllerProvider.notifier)
                                  .updateActiveProfile(
                                    profile.copyWith(
                                      carrier: nextCarrier,
                                      carrierManualOverride: !isAuto,
                                    ),
                                  );
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: AppTokens.space12),
                      const ShadSeparator.horizontal(),
                      const SizedBox(height: AppTokens.space12),
                      Row(
                        children: [
                          Expanded(
                            child: ShadButton.outline(
                              size: ShadButtonSize.sm,
                              onPressed: () =>
                                  _showCredentialsDialog(context, ref, profile),
                              child: Text(
                                profile.hasCredentials
                                    ? 'Update Credentials'
                                    : 'Add Admin Password',
                              ),
                            ),
                          ),
                          const SizedBox(width: AppTokens.space8),
                          ShadButton.destructive(
                            size: ShadButtonSize.sm,
                            onPressed: () => _confirmDeleteProfile(
                              context,
                              ref,
                              profile,
                            ),
                            child: const Icon(LucideIcons.trash2, size: 14),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppTokens.space16),
              ],

              // Polling & Background Service Section
              _SectionHeader(title: 'BACKGROUND MONITORING'),
              ShadCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.space16,
                  vertical: AppTokens.space12,
                ),
                child: Column(
                  children: [
                    _SettingControlRow(
                      label: 'Status-Bar Telemetry',
                      sublabel: 'Connected-device service pauses off-network',
                      control: ShadSwitch(
                        value: prefs.backgroundMonitoringEnabled,
                        onChanged: (v) => prefsNotifier.update(
                          prefs.copyWith(backgroundMonitoringEnabled: v),
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: ShadSeparator.horizontal(),
                    ),
                    _SettingControlRow(
                      label: 'Polling Interval',
                      sublabel: 'Higher intervals conserve phone battery',
                      control: SizedBox(
                        width: 112,
                        child: ShadSelect<int>(
                          initialValue: prefs.pollingIntervalSeconds,
                          selectedOptionBuilder: (ctx, val) => Text(
                            '${val}s',
                            style: AppTypography.mono(
                              size: 13,
                              color: cs.foreground,
                            ),
                          ),
                          options: [
                            for (final sec in NetworkConstants
                                .pollingIntervalOptionsSeconds)
                              ShadOption<int>(
                                value: sec,
                                child: Text('${sec}s'),
                              ),
                          ],
                          onChanged: (val) {
                            FocusManager.instance.primaryFocus?.unfocus();
                            if (val == null) return;
                            prefsNotifier.update(
                              prefs.copyWith(pollingIntervalSeconds: val),
                            );
                          },
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: ShadSeparator.horizontal(),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: ShadButton.outline(
                            size: ShadButtonSize.sm,
                            onPressed: () =>
                                _requestAndroidPermissions(context, ref),
                            child: const Text(
                              'App Permissions',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppTokens.space8),
                    Row(
                      children: [
                        Expanded(
                          child: ShadButton.ghost(
                            size: ShadButtonSize.sm,
                            onPressed: () =>
                                _requestIgnoreBatteryOptimization(context),
                            child: const Text(
                              'Battery Optimization',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: AppTokens.space16),

              // Threshold Alerts Section (FR-05)
              _SectionHeader(title: 'SMART THRESHOLD ALERTS'),
              ShadCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.space16,
                  vertical: AppTokens.space12,
                ),
                child: Column(
                  children: [
                    _SettingControlRow(
                      label: 'Low Battery Alerts',
                      sublabel:
                          'Warn at ${prefs.lowBatteryWarningThreshold}%, critical at ${prefs.criticalBatteryThreshold}%',
                      control: ShadSwitch(
                        value: prefs.lowBatteryAlertsEnabled,
                        onChanged: (v) => prefsNotifier.update(
                          prefs.copyWith(lowBatteryAlertsEnabled: v),
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: ShadSeparator.horizontal(),
                    ),
                    _SettingControlRow(
                      label: 'Warning Threshold',
                      sublabel: 'Fires once per discharge cycle',
                      control: SizedBox(
                        width: 112,
                        child: ShadSelect<int>(
                          initialValue: prefs.lowBatteryWarningThreshold,
                          selectedOptionBuilder: (ctx, val) => Text(
                            '$val%',
                            style: AppTypography.mono(
                              size: 13,
                              color: cs.foreground,
                            ),
                          ),
                          options: const [
                            ShadOption<int>(value: 15, child: Text('15%')),
                            ShadOption<int>(value: 20, child: Text('20%')),
                            ShadOption<int>(value: 25, child: Text('25%')),
                            ShadOption<int>(value: 30, child: Text('30%')),
                          ],
                          onChanged: (val) {
                            FocusManager.instance.primaryFocus?.unfocus();
                            if (val == null) return;
                            prefsNotifier.update(
                              prefs.copyWith(lowBatteryWarningThreshold: val),
                            );
                          },
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: ShadSeparator.horizontal(),
                    ),
                    _SettingControlRow(
                      label: 'Full Charge Protection',
                      sublabel: 'Alert at 100% to prevent battery swelling',
                      control: ShadSwitch(
                        value: prefs.fullChargeAlertEnabled,
                        onChanged: (v) => prefsNotifier.update(
                          prefs.copyWith(fullChargeAlertEnabled: v),
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: ShadSeparator.horizontal(),
                    ),
                    _SettingControlRow(
                      label: 'Low Data Balance Alert',
                      sublabel: prefs.lowDataThresholdMb >= 1024
                          ? 'Notify below ${(prefs.lowDataThresholdMb / 1024).toStringAsFixed(0)} GB'
                          : 'Notify below ${prefs.lowDataThresholdMb.toInt()} MB',
                      control: ShadSwitch(
                        value: prefs.lowDataAlertEnabled,
                        onChanged: (v) => prefsNotifier.update(
                          prefs.copyWith(lowDataAlertEnabled: v),
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: ShadSeparator.horizontal(),
                    ),
                    _SettingControlRow(
                      label: 'Low Data Threshold',
                      sublabel: 'Applies to active carrier plan',
                      control: SizedBox(
                        width: 112,
                        child: ShadSelect<double>(
                          key: const Key('low_data_threshold_select'),
                          initialValue: prefs.lowDataThresholdMb,
                          selectedOptionBuilder: (ctx, val) => Text(
                            val >= 1024
                                ? '${(val / 1024).toStringAsFixed(0)} GB'
                                : '${val.toInt()} MB',
                            style: AppTypography.mono(
                              size: 13,
                              color: cs.foreground,
                            ),
                          ),
                          options: const [
                            ShadOption<double>(
                              value: 250.0,
                              child: Text('250 MB'),
                            ),
                            ShadOption<double>(
                              value: 500.0,
                              child: Text('500 MB'),
                            ),
                            ShadOption<double>(
                              value: 1024.0,
                              child: Text('1 GB'),
                            ),
                            ShadOption<double>(
                              value: 2048.0,
                              child: Text('2 GB'),
                            ),
                          ],
                          onChanged: (val) {
                            FocusManager.instance.primaryFocus?.unfocus();
                            if (val == null) return;
                            prefsNotifier.update(
                              prefs.copyWith(lowDataThresholdMb: val),
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: AppTokens.space16),

              // Appearance & Advanced Section
              _SectionHeader(title: 'APPEARANCE & DIAGNOSTICS'),
              ShadCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.space16,
                  vertical: AppTokens.space12,
                ),
                child: Column(
                  children: [
                    _SettingControlRow(
                      label: 'Theme',
                      sublabel: 'Zinc dark or crisp light surface',
                      control: SizedBox(
                        width: 112,
                        child: ShadSelect<String>(
                          initialValue: themeSelection,
                          selectedOptionBuilder: (ctx, val) => Text(
                            val == 'dark'
                                ? 'Dark'
                                : (val == 'light' ? 'Light' : 'System'),
                            style: AppTypography.ui(
                              size: 13,
                              color: cs.foreground,
                            ),
                          ),
                          options: const [
                            ShadOption<String>(
                              value: 'system',
                              child: Text('System'),
                            ),
                            ShadOption<String>(
                              value: 'dark',
                              child: Text('Dark'),
                            ),
                            ShadOption<String>(
                              value: 'light',
                              child: Text('Light'),
                            ),
                          ],
                          onChanged: (val) {
                            FocusManager.instance.primaryFocus?.unfocus();
                            if (val == null) return;
                            prefsNotifier.update(
                              prefs.copyWith(
                                useSystemTheme: val == 'system',
                                darkModePreferred: val != 'light',
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: ShadSeparator.horizontal(),
                    ),
                    InkWell(
                      onTap: () => context.push('/onboarding'),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            Icon(
                              LucideIcons.plus,
                              size: 16,
                              color: cs.mutedForeground,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Add Another MiFi Profile',
                                style: AppTypography.ui(
                                  size: 14,
                                  color: cs.foreground,
                                ),
                              ),
                            ),
                            Icon(
                              LucideIcons.chevronRight,
                              size: 16,
                              color: cs.mutedForeground,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: ShadSeparator.horizontal(),
                    ),
                    InkWell(
                      onTap: () => context.push('/diagnostics'),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            Icon(
                              LucideIcons.terminal,
                              size: 16,
                              color: cs.mutedForeground,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Firmware Diagnostics Console',
                                    style: AppTypography.ui(
                                      size: 14,
                                      color: cs.foreground,
                                    ),
                                  ),
                                  Text(
                                    'Test gateway probes & export redacted logs',
                                    style: AppTypography.muted(context, size: 11.5),
                                  ),
                                ],
                              ),
                            ),
                            Icon(
                              LucideIcons.chevronRight,
                              size: 16,
                              color: cs.mutedForeground,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _requestAndroidPermissions(
    BuildContext context,
    WidgetRef ref,
  ) async {
    await showModernPermissionSheet(
      context: context,
      permissionService: ref.read(permissionServiceProvider),
    );
    await ref.read(mifiControllerProvider.notifier).refreshCurrentWifi();
  }

  Future<void> _requestIgnoreBatteryOptimization(BuildContext context) async {
    try {
      await Permission.ignoreBatteryOptimizations.request();
    } catch (_) {}
  }

  void _showCredentialsDialog(
    BuildContext context,
    WidgetRef ref,
    MiFiProfile profile,
  ) {
    final userCtrl = TextEditingController(text: profile.username);
    final passCtrl = TextEditingController();
    var saving = false;

    showShadDialog<void>(
      context: context,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            return ShadDialog(
              title: const Text('Router Admin Credentials'),
              description: Text(
                'Validated against ${profile.gatewayIp} and stored in Android Keystore.',
              ),
              actions: [
                ShadButton.outline(
                  onPressed: saving ? null : () => Navigator.of(dialogCtx).pop(),
                  child: const Text('Cancel'),
                ),
                ShadButton(
                  onPressed: saving
                      ? null
                      : () async {
                          setLocal(() => saving = true);
                          final res = await ref
                              .read(mifiControllerProvider.notifier)
                              .saveCredentialsForActive(
                                MiFiCredentials(
                                  username: userCtrl.text.trim().isEmpty
                                      ? 'admin'
                                      : userCtrl.text.trim(),
                                  password: passCtrl.text,
                                ),
                              );
                          if (!dialogCtx.mounted) return;
                          Navigator.of(dialogCtx).pop();
                          if (!context.mounted) return;
                          ShadToaster.of(context).show(
                            ShadToast(
                              title: Text(res.ok ? 'Saved' : 'Verification Failed'),
                              description: Text(res.message),
                            ),
                          );
                        },
                  child: Text(saving ? 'Verifying...' : 'Verify & Save'),
                ),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ShadInput(
                      controller: userCtrl,
                      placeholder: const Text('Username (default: admin)'),
                    ),
                    const SizedBox(height: 10),
                    ShadInput(
                      controller: passCtrl,
                      obscureText: true,
                      placeholder: const Text('Admin password'),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _confirmDeleteProfile(
    BuildContext context,
    WidgetRef ref,
    MiFiProfile profile,
  ) {
    showShadDialog<void>(
      context: context,
      builder: (dialogCtx) {
        return ShadDialog.alert(
          title: const Text('Delete MiFi profile?'),
          description: Text(
            'Removes "${profile.name}", its encrypted credentials, and local balance history.',
          ),
          actions: [
            ShadButton.outline(
              onPressed: () => Navigator.of(dialogCtx).pop(),
              child: const Text('Cancel'),
            ),
            ShadButton.destructive(
              onPressed: () async {
                Navigator.of(dialogCtx).pop();
                await ref
                    .read(mifiControllerProvider.notifier)
                    .deleteProfile(profile.id);
              },
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 2),
      child: Text(title, style: AppTypography.sectionLabel(context)),
    );
  }
}

class _SettingControlRow extends StatelessWidget {
  const _SettingControlRow({
    required this.label,
    required this.sublabel,
    required this.control,
  });

  final String label;
  final String sublabel;
  final Widget control;

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: AppTypography.ui(
                  size: 13.5,
                  weight: FontWeight.w500,
                  color: cs.foreground,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                sublabel,
                style: AppTypography.muted(context, size: 11.5),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        control,
      ],
    );
  }
}
