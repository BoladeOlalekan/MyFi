import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../services/permission_service.dart';
import '../theme/app_theme.dart';

/// Modern mobile bottom sheet primer that explains each Android permission
/// cleanly before invoking native Android runtime dialogs sequentially.
Future<AppPermissionsSnapshot?> showModernPermissionSheet({
  required BuildContext context,
  required PermissionService permissionService,
}) {
  return showModalBottomSheet<AppPermissionsSnapshot>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.65),
    builder: (ctx) => _PermissionPrimerSheet(
      permissionService: permissionService,
    ),
  );
}

class _PermissionPrimerSheet extends StatefulWidget {
  const _PermissionPrimerSheet({required this.permissionService});

  final PermissionService permissionService;

  @override
  State<_PermissionPrimerSheet> createState() => _PermissionPrimerSheetState();
}

class _PermissionPrimerSheetState extends State<_PermissionPrimerSheet> {
  AppPermissionsSnapshot _snapshot = const AppPermissionsSnapshot();
  bool _requesting = false;

  @override
  void initState() {
    super.initState();
    _loadStatus();
  }

  Future<void> _loadStatus() async {
    final current = await widget.permissionService.checkAll();
    if (!mounted) return;
    setState(() => _snapshot = current);
  }

  Future<void> _grantAll() async {
    HapticFeedback.lightImpact();
    setState(() => _requesting = true);
    final updated = await widget.permissionService.requestAll(
      includeBatteryOptimization: true,
    );
    if (!mounted) return;
    setState(() {
      _snapshot = updated;
      _requesting = false;
    });
    if (updated.allEssentialGranted) {
      Navigator.of(context).pop(updated);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return Container(
      decoration: BoxDecoration(
        color: cs.card,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        border: Border(
          top: BorderSide(color: cs.border, width: 1),
          left: BorderSide(color: cs.border, width: 1),
          right: BorderSide(color: cs.border, width: 1),
        ),
      ),
      padding: EdgeInsets.fromLTRB(
        AppTokens.space24,
        AppTokens.space12,
        AppTokens.space24,
        bottomInset + AppTokens.space24,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Drag handle
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: cs.border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: AppTokens.space24),

          // Header icon & title
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: cs.muted,
                  borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                  border: Border.all(color: cs.border),
                ),
                child: Icon(
                  LucideIcons.shieldCheck,
                  size: 20,
                  color: cs.foreground,
                ),
              ),
              const SizedBox(width: AppTokens.space12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Allow device access',
                      style: AppTypography.ui(
                        size: 18,
                        weight: FontWeight.w600,
                        color: cs.foreground,
                        letterSpacing: -0.3,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Required on Android for MiFi Wi-Fi discovery and live battery monitoring.',
                      style: AppTypography.muted(context, size: 12.5),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: AppTokens.space24),

          _PermissionItemRow(
            icon: LucideIcons.wifi,
            title: 'Location (Wi-Fi Discovery)',
            subtitle:
                'Reads your active MiFi SSID & gateway IP and pauses polling off-network.',
            granted: _snapshot.locationGranted,
            denied: _snapshot.locationPermanentlyDenied,
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: ShadSeparator.horizontal(),
          ),
          _PermissionItemRow(
            icon: LucideIcons.bell,
            title: 'Notifications',
            subtitle:
                'Shows live MiFi battery in your status bar and alerts at low or full charge.',
            granted: _snapshot.notificationGranted,
            denied: _snapshot.notificationPermanentlyDenied,
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: ShadSeparator.horizontal(),
          ),
          _PermissionItemRow(
            icon: LucideIcons.batteryCharging,
            title: 'Unrestricted Background',
            subtitle:
                'Optional — prevents OEM battery savers from stopping MiFi telemetry.',
            granted: _snapshot.batteryOptimizationIgnored,
            optional: true,
          ),

          const SizedBox(height: AppTokens.space24),

          if (_snapshot.hasPermanentlyDenied) ...[
            ShadButton(
              onPressed: () async {
                await widget.permissionService.openSystemAppSettings();
              },
              child: const Text('Open Android Settings'),
            ),
            const SizedBox(height: AppTokens.space8),
          ] else ...[
            ShadButton(
              onPressed: _requesting ? null : _grantAll,
              child: Text(_requesting ? 'Requesting access...' : 'Continue'),
            ),
            const SizedBox(height: AppTokens.space8),
          ],

          ShadButton.ghost(
            onPressed: () async {
              await widget.permissionService.markFirstLaunchPromptCompleted();
              if (!context.mounted) return;
              Navigator.of(context).pop(_snapshot);
            },
            child: Text(
              _snapshot.allEssentialGranted ? 'Done' : 'Skip for now',
            ),
          ),
        ],
      ),
    );
  }
}

class _PermissionItemRow extends StatelessWidget {
  const _PermissionItemRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.granted,
    this.denied = false,
    this.optional = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final bool granted;
  final bool denied;
  final bool optional;

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: cs.muted,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: cs.border),
          ),
          child: Icon(
            icon,
            size: 16,
            color: granted ? AppTokens.batteryHealthy : cs.foreground,
          ),
        ),
        const SizedBox(width: AppTokens.space12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      style: AppTypography.ui(
                        size: 13.5,
                        weight: FontWeight.w600,
                        color: cs.foreground,
                      ),
                    ),
                  ),
                  if (granted)
                    const Icon(
                      LucideIcons.circleCheck,
                      size: 15,
                      color: AppTokens.batteryHealthy,
                    )
                  else if (denied)
                    const Icon(
                      LucideIcons.circleAlert,
                      size: 15,
                      color: AppTokens.batteryCritical,
                    )
                  else if (optional)
                    Text(
                      'Optional',
                      style: AppTypography.mono(
                        size: 10.5,
                        color: cs.mutedForeground,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                style: AppTypography.muted(context, size: 12),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
