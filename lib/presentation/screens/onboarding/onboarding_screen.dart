import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../core/constants/carrier_constants.dart';
import '../../../core/constants/network_constants.dart';
import '../../../core/errors/mifi_exceptions.dart';
import '../../../domain/entities/mifi_credentials.dart';
import '../../../domain/usecases/auto_detect_mifi.dart';
import '../../../services/permission_service.dart';
import '../../providers/app_providers.dart';
import '../../theme/app_theme.dart';
import '../../widgets/myfi_logo_mark.dart';
import '../../widgets/permission_primer_sheet.dart';
import '../../widgets/telemetry_widgets.dart';

/// FR-01 & FR-02: First-Launch Permissions, Auto-Discovery, and One-Time Credential Setup.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key, this.allowBack = false});

  final bool allowBack;

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final _manualIpController = TextEditingController();
  final _usernameController = TextEditingController(text: 'admin');
  final _passwordController = TextEditingController();

  bool _isScanning = false;
  bool _isVerifying = false;
  bool _obscurePassword = true;
  bool _showManualIp = false;
  int _scanSecondsLeft = NetworkConstants.autoDetectTimeout.inSeconds;
  int _scanAttemptToken = 0;
  Timer? _scanCountdownTimer;
  String? _errorMessage;

  AutoDetectResult? _detected;
  AppPermissionsSnapshot _permissions = const AppPermissionsSnapshot();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkAndPromptPermissionsOnLaunch();
    });
  }

  @override
  void dispose() {
    _scanCountdownTimer?.cancel();
    _manualIpController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _checkAndPromptPermissionsOnLaunch() async {
    final permService = ref.read(permissionServiceProvider);
    final current = await permService.checkAll();
    if (!mounted) return;
    setState(() => _permissions = current);

    final shouldPrompt = await permService.shouldAutoPromptOnLaunch();
    if (!mounted) return;
    if (shouldPrompt) {
      await _openPermissionSheet();
    }
  }

  Future<void> _openPermissionSheet() async {
    final permService = ref.read(permissionServiceProvider);
    final updated = await showModernPermissionSheet(
      context: context,
      permissionService: permService,
    );
    if (!mounted) return;
    final fresh = updated ?? await permService.checkAll();
    if (!mounted) return;
    setState(() => _permissions = fresh);
    // Re-read Wi-Fi SSID & gateway immediately after Location is granted
    await ref.read(mifiControllerProvider.notifier).refreshCurrentWifi();
  }

  void _cancelScan() {
    _scanAttemptToken++;
    _scanCountdownTimer?.cancel();
    setState(() {
      _isScanning = false;
    });
  }

  Future<void> _scanRouter() async {
    HapticFeedback.lightImpact();
    final attempt = ++_scanAttemptToken;
    _scanCountdownTimer?.cancel();

    setState(() {
      _isScanning = true;
      _scanSecondsLeft = NetworkConstants.autoDetectTimeout.inSeconds;
      _errorMessage = null;
    });

    _scanCountdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || attempt != _scanAttemptToken) {
        timer.cancel();
        return;
      }
      if (_scanSecondsLeft > 1) {
        setState(() => _scanSecondsLeft--);
      } else {
        timer.cancel();
      }
    });

    try {
      final result = await ref.read(autoDetectMiFiProvider).discover(
            manualGatewayIp:
                _showManualIp ? _manualIpController.text.trim() : null,
          );
      if (!mounted || attempt != _scanAttemptToken) return;
      _scanCountdownTimer?.cancel();
      setState(() {
        _detected = result;
        _isScanning = false;
      });
    } on MiFiException catch (e) {
      if (!mounted || attempt != _scanAttemptToken) return;
      _scanCountdownTimer?.cancel();
      setState(() {
        _isScanning = false;
        _errorMessage = e.userMessage;
      });
    } catch (_) {
      if (!mounted || attempt != _scanAttemptToken) return;
      _scanCountdownTimer?.cancel();
      setState(() {
        _isScanning = false;
        _errorMessage =
            'Could not reach a MiFi gateway. Check your Wi-Fi connection or enter the router IP manually.';
      });
    }
  }

  Future<void> _verifyAndSaveCredentials() async {
    final detected = _detected;
    if (detected == null) return;
    final password = _passwordController.text;
    final username = _usernameController.text.trim().isEmpty
        ? 'admin'
        : _usernameController.text.trim();

    if (password.isEmpty) {
      setState(() {
        _errorMessage =
            'Enter your router admin password or skip for read-only mode.';
      });
      return;
    }

    setState(() {
      _isVerifying = true;
      _errorMessage = null;
    });

    try {
      final creds = MiFiCredentials(username: username, password: password);
      final valid = await ref
          .read(mifiRepositoryProvider)
          .verifyAndSaveCredentials(detected.profile, creds);

      if (!mounted) return;
      if (!valid) {
        setState(() {
          _isVerifying = false;
          _errorMessage =
              'Router rejected those credentials. Verify your admin password.';
        });
        return;
      }

      await ref.read(mifiControllerProvider.notifier).saveAndActivateProfile(
            detected.profile,
            credentials: creds,
          );

      if (!mounted) return;
      context.go('/dashboard');
    } on MiFiException catch (e) {
      if (!mounted) return;
      setState(() {
        _isVerifying = false;
        _errorMessage = e.userMessage;
      });
    }
  }

  Future<void> _saveReadOnly() async {
    final detected = _detected;
    if (detected == null) return;
    setState(() => _isVerifying = true);
    await ref
        .read(mifiControllerProvider.notifier)
        .saveAndActivateProfile(detected.profile);
    if (!mounted) return;
    context.go('/dashboard');
  }

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    final wifi = ref.watch(mifiControllerProvider).currentWifi;

    return Scaffold(
      backgroundColor: cs.background,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.screenPaddingH,
            vertical: AppTokens.space16,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Top bar
              Row(
                children: [
                  if (widget.allowBack) ...[
                    ShadButton.ghost(
                      size: ShadButtonSize.sm,
                      padding: const EdgeInsets.all(8),
                      onPressed: () => context.pop(),
                      child: Icon(
                        LucideIcons.arrowLeft,
                        size: 18,
                        color: cs.foreground,
                      ),
                    ),
                    const SizedBox(width: AppTokens.space8),
                  ],
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: cs.card,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: cs.border),
                    ),
                    child: const Center(
                      child: MyFiLogoMark(size: 18),
                    ),
                  ),
                  const SizedBox(width: AppTokens.space8),
                  Text(
                    'MyFi',
                    style: AppTypography.ui(
                      size: 15,
                      weight: FontWeight.w600,
                      color: cs.foreground,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const Spacer(),
                  ShadBadge.outline(
                    child: Text(
                      'LAN ONLY',
                      style: AppTypography.mono(
                        size: 10,
                        color: cs.mutedForeground,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  ShadButton.ghost(
                    size: ShadButtonSize.sm,
                    padding: const EdgeInsets.all(6),
                    onPressed: () => context.push('/diagnostics'),
                    child: Icon(
                      LucideIcons.terminal,
                      size: 15,
                      color: cs.mutedForeground,
                    ),
                  ),
                ],
              ),

              const SizedBox(height: AppTokens.space24),

              Text(
                _detected == null ? 'Connect your MiFi' : 'Router credentials',
                style: AppTypography.ui(
                  size: 24,
                  weight: FontWeight.w600,
                  color: cs.foreground,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: AppTokens.space8),
              Text(
                _detected == null
                    ? 'Join your portable MiFi Wi-Fi network to auto-detect the gateway, firmware driver, and SIM carrier.'
                    : 'Enter your MiFi admin password once to enable SMS balance parsing, USSD queries, and connected device lists.',
                style: AppTypography.ui(
                  size: 14,
                  color: cs.mutedForeground,
                  height: 1.45,
                ),
              ),

              const SizedBox(height: AppTokens.space24),

              if (!_permissions.allEssentialGranted) ...[
                _buildPermissionsCard(context),
                const SizedBox(height: AppTokens.space16),
              ],

              if (_errorMessage != null) ...[
                InlineNoticeBanner(
                  message: _errorMessage!,
                  isError: true,
                  actionLabel: 'Inspect',
                  onAction: () => context.push('/diagnostics'),
                ),
                const SizedBox(height: AppTokens.space16),
              ],

              if (_detected == null)
                _buildDiscoveryCard(context, wifi)
              else
                _buildCredentialsCard(context, _detected!),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPermissionsCard(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    return ShadCard(
      padding: const EdgeInsets.all(AppTokens.space12),
      child: Row(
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
              LucideIcons.shieldAlert,
              size: 16,
              color: AppTokens.batteryWarning,
            ),
          ),
          const SizedBox(width: AppTokens.space12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Device permissions needed',
                  style: AppTypography.ui(
                    size: 13.5,
                    weight: FontWeight.w600,
                    color: cs.foreground,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Allow Location & Notifications for Wi-Fi SSID and live battery alerts.',
                  style: AppTypography.muted(context, size: 11.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppTokens.space8),
          ShadButton.outline(
            size: ShadButtonSize.sm,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            onPressed: _openPermissionSheet,
            child: const Text('Allow'),
          ),
        ],
      ),
    );
  }

  Widget _buildDiscoveryCard(BuildContext context, dynamic wifi) {
    final cs = ShadTheme.of(context).colorScheme;
    final isWifi = wifi?.isConnectedToWifi == true;
    final ssidText = (wifi?.ssid as String?) ??
        (isWifi ? 'Connected Wi-Fi' : 'Not on Wi-Fi');
    final gwText = (wifi?.gatewayIp as String?) ?? 'Auto-resolve';

    final manualRaw = _manualIpController.text.trim();
    final isManualIpValid =
        NetworkConstants.normalizeGatewayIp(manualRaw) != null;
    final canSubmit = !_isScanning && (!_showManualIp || isManualIpValid);
    final buttonLabel = _isScanning
        ? (_showManualIp
            ? 'Connecting... ${_scanSecondsLeft}s'
            : 'Probing... ${_scanSecondsLeft}s')
        : (_showManualIp ? 'Connect to Gateway' : 'Auto-Detect Router');

    return ShadCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              ConnectionStatusDot(isOnline: isWifi),
              const SizedBox(width: AppTokens.space8),
              Expanded(
                child: Text(
                  ssidText,
                  style: AppTypography.ui(
                    size: 14,
                    weight: FontWeight.w500,
                    color: cs.foreground,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                gwText,
                style: AppTypography.mono(
                  size: 12,
                  color: cs.mutedForeground,
                ),
              ),
              const SizedBox(width: 4),
              GestureDetector(
                onTap: () {
                  HapticFeedback.lightImpact();
                  ref
                      .read(mifiControllerProvider.notifier)
                      .refreshCurrentWifi();
                },
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Icon(
                    LucideIcons.refreshCw,
                    size: 13,
                    color: cs.mutedForeground,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space12),
          const ShadSeparator.horizontal(),
          const SizedBox(height: AppTokens.space12),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Manual gateway IP override',
                  style: AppTypography.ui(
                    size: 13,
                    color: cs.mutedForeground,
                  ),
                ),
              ),
              const SizedBox(width: AppTokens.space8),
              ShadSwitch(
                value: _showManualIp,
                onChanged: (v) => setState(() => _showManualIp = v),
              ),
            ],
          ),
          if (_showManualIp) ...[
            const SizedBox(height: AppTokens.space12),
            ShadInput(
              controller: _manualIpController,
              placeholder: const Text('e.g. 192.168.8.1 or 192.168.0.1'),
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) {
                if (canSubmit) _scanRouter();
              },
              style: AppTypography.mono(size: 13, color: cs.foreground),
            ),
            if (manualRaw.isNotEmpty && !isManualIpValid) ...[
              const SizedBox(height: 6),
              Text(
                'Enter a valid private LAN IP (192.168.x.x, 10.x.x.x, or 172.16–31.x.x).',
                style: AppTypography.ui(
                  size: 11.5,
                  color: AppTokens.batteryCritical,
                ),
              ),
            ],
          ],
          const SizedBox(height: AppTokens.space16),
          ShadButton(
            key: const Key('auto_detect_router_button'),
            onPressed: canSubmit ? _scanRouter : null,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_isScanning)
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: cs.primaryForeground,
                    ),
                  )
                else
                  Icon(
                    _showManualIp ? LucideIcons.plug : LucideIcons.radar,
                    size: 15,
                    color: cs.primaryForeground,
                  ),
                const SizedBox(width: AppTokens.space8),
                Text(buttonLabel),
              ],
            ),
          ),
          if (_isScanning) ...[
            const SizedBox(height: AppTokens.space4),
            ShadButton.ghost(
              size: ShadButtonSize.sm,
              onPressed: _cancelScan,
              child: const Text('Cancel'),
            ),
          ],
          const SizedBox(height: AppTokens.space8),
          Text(
            'Supports Huawei, ZTE, Tozed ZLT, Alcatel/TCL, TP-Link, Boosteven (M028T), and D-Link MiFi gateways over local LAN.',
            style: AppTypography.muted(context, size: 11.5),
          ),
        ],
      ),
    );
  }

  Widget _buildCredentialsCard(BuildContext context, AutoDetectResult result) {
    final cs = ShadTheme.of(context).colorScheme;
    final profile = result.profile;

    return ShadCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      profile.name,
                      style: AppTypography.ui(
                        size: 15,
                        weight: FontWeight.w600,
                        color: cs.foreground,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${profile.driverType.displayName} • ${profile.gatewayIp}',
                      style: AppTypography.mono(
                        size: 12,
                        color: cs.mutedForeground,
                      ),
                    ),
                  ],
                ),
              ),
              if (profile.carrier != CarrierType.unknown)
                CarrierBadge(carrier: profile.carrier),
            ],
          ),
          const SizedBox(height: AppTokens.space12),
          const ShadSeparator.horizontal(),
          const SizedBox(height: AppTokens.space16),
          Text('Admin Username', style: AppTypography.sectionLabel(context)),
          const SizedBox(height: 6),
          ShadInput(
            controller: _usernameController,
            placeholder: const Text('admin'),
          ),
          const SizedBox(height: AppTokens.space12),
          Text('Admin Password', style: AppTypography.sectionLabel(context)),
          const SizedBox(height: 6),
          ShadInput(
            controller: _passwordController,
            obscureText: _obscurePassword,
            placeholder: const Text('Router web portal password'),
            trailing: GestureDetector(
              onTap: () => setState(() => _obscurePassword = !_obscurePassword),
              child: Icon(
                _obscurePassword ? LucideIcons.eye : LucideIcons.eyeOff,
                size: 16,
                color: cs.mutedForeground,
              ),
            ),
          ),
          const SizedBox(height: AppTokens.space8),
          Row(
            children: [
              Icon(
                LucideIcons.shieldCheck,
                size: 13,
                color: cs.mutedForeground,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Encrypted in Android Keystore. Never leaves your device.',
                  style: AppTypography.muted(context, size: 11.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space16),
          ShadButton(
            onPressed: _isVerifying ? null : _verifyAndSaveCredentials,
            child: Text(
              _isVerifying ? 'Verifying with router...' : 'Verify & Continue',
            ),
          ),
          const SizedBox(height: AppTokens.space8),
          ShadButton.outline(
            key: const Key('skip_credentials_button'),
            onPressed: _isVerifying ? null : _saveReadOnly,
            child: const Text('Skip (Read-Only)'),
          ),
          const SizedBox(height: AppTokens.space4),
          ShadButton.ghost(
            onPressed: () => setState(() {
              _detected = null;
              _errorMessage = null;
            }),
            child: const Text('Scan another gateway'),
          ),
        ],
      ),
    );
  }
}
