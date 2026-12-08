import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../core/constants/carrier_constants.dart';
import '../../../core/utils/formatters.dart';
import '../../../domain/entities/battery_info.dart';
import '../../../domain/entities/mifi_profile.dart';
import '../../providers/app_providers.dart';
import '../../theme/app_theme.dart';
import '../../widgets/telemetry_widgets.dart';

/// FR-03 & Section 8.4: Precision Hardware-Utility Live Telemetry Dashboard.
class DashboardScreen extends ConsumerWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = ShadTheme.of(context).colorScheme;
    final state = ref.watch(mifiControllerProvider);
    final controller = ref.read(mifiControllerProvider.notifier);
    final profile = state.activeProfile;

    if (profile == null) {
      return Scaffold(
        backgroundColor: cs.background,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(AppTokens.screenPaddingH),
              child: StatusEmptyCard(
                icon: LucideIcons.router,
                title: 'No MiFi profile configured',
                description:
                    'Connect your phone to a Huawei or ZTE portable MiFi Wi-Fi hotspot to start monitoring.',
                actionLabel: 'Set Up MiFi',
                onAction: () => context.go('/onboarding'),
              ),
            ),
          ),
        ),
      );
    }

    final status = state.status;
    final balance = state.latestBalance;
    final carrier = state.effectiveCarrier;

    return Scaffold(
      backgroundColor: cs.background,
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          color: cs.foreground,
          backgroundColor: cs.card,
          onRefresh: () async {
            HapticFeedback.lightImpact();
            await controller.pollNow();
          },
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  AppTokens.screenPaddingH,
                  AppTokens.space12,
                  AppTokens.screenPaddingH,
                  MediaQuery.paddingOf(context).bottom + 84,
                ),
                sliver: SliverList(
                  delegate: SliverChildListDelegate([
                    // 1. Minimal Top Bar: Profile switcher pill (left) + live dot & refresh (right)
                    _buildTopBar(context, ref, state, profile),
                    const SizedBox(height: AppTokens.space16),

                    // Off-network or poll error notice
                    if (state.isOffNetwork) ...[
                      InlineNoticeBanner(
                        message:
                            'Paused — connect to ${profile.ssid} to resume live polling.',
                        actionLabel: 'Retry',
                        onAction: () => controller.pollNow(),
                      ),
                      const SizedBox(height: AppTokens.space12),
                    ] else if (state.errorMessage != null) ...[
                      InlineNoticeBanner(
                        message: state.errorMessage!,
                        isError: true,
                        actionLabel: 'Retry',
                        onAction: () => controller.pollNow(),
                      ),
                      const SizedBox(height: AppTokens.space12),
                    ],

                    // 2. Hero Battery Telemetry Card
                    _buildHeroBatteryCard(context, ref, state, profile),
                    const SizedBox(height: AppTokens.space12),

                    // 3. Two-Column Bento Row (Carrier Data Balance | Network & Clients)
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: _buildDataBalanceBentoCard(
                              context,
                              ref,
                              state,
                              carrier,
                            ),
                          ),
                          const SizedBox(width: AppTokens.space12),
                          Expanded(
                            child: _buildNetworkClientsBentoCard(
                              context,
                              state,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: AppTokens.space12),

                    // 4. Session Activity & Hardware Telemetry Rows
                    _buildSessionDetailsCard(
                      context,
                      profile: profile,
                      status: status,
                      balance: balance,
                    ),
                  ]),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    WidgetRef ref,
    MiFiAppState state,
    MiFiProfile profile,
  ) {
    final cs = ShadTheme.of(context).colorScheme;
    final isOnline = !state.isOffNetwork && state.errorMessage == null;

    return Row(
      children: [
        Flexible(
          child: GestureDetector(
            onTap: () => _showProfileSwitcherSheet(context, ref, state),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: cs.card,
                borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                border: Border.all(color: cs.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CarrierDot(carrier: state.effectiveCarrier, size: 8),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      profile.name,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.ui(
                        size: 13.5,
                        weight: FontWeight.w600,
                        color: cs.foreground,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    LucideIcons.chevronsUpDown,
                    size: 14,
                    color: cs.mutedForeground,
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(width: AppTokens.space8),
        const Spacer(),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConnectionStatusDot(
              isOnline: isOnline,
              isPolling: state.isPolling,
            ),
            const SizedBox(width: 6),
            Text(
              state.isOffNetwork
                  ? 'Paused'
                  : (state.isPolling ? 'Syncing' : 'Live'),
              style: AppTypography.mono(
                size: 11.5,
                color: cs.mutedForeground,
              ),
            ),
            const SizedBox(width: 6),
            ShadButton.ghost(
              key: const Key('dashboard_refresh_button'),
              size: ShadButtonSize.sm,
              padding: const EdgeInsets.all(8),
              onPressed: state.isPolling
                  ? null
                  : () {
                      HapticFeedback.lightImpact();
                      ref.read(mifiControllerProvider.notifier).pollNow();
                    },
              child: Icon(
                LucideIcons.refreshCw,
                size: 16,
                color: cs.foreground,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildHeroBatteryCard(
    BuildContext context,
    WidgetRef ref,
    MiFiAppState state,
    MiFiProfile profile,
  ) {
    final cs = ShadTheme.of(context).colorScheme;
    final status = state.status;

    if (status == null && state.isPolling) {
      return const ShadCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TelemetrySkeleton(width: 90, height: 14),
            SizedBox(height: 12),
            TelemetrySkeleton(width: 140, height: 48),
            SizedBox(height: 16),
            TelemetrySkeleton(height: 10),
          ],
        ),
      );
    }

    final battery = status?.battery;
    final pct = battery?.percentage ?? 0;
    final chargingState = battery?.chargingState ?? BatteryChargingState.unknown;
    final isAcPower = chargingState == BatteryChargingState.noBattery;
    final accent = AppTokens.batteryColor(pct);

    final runtimeText = switch (chargingState) {
      BatteryChargingState.charging => 'Charging via USB',
      BatteryChargingState.full => 'Fully charged — safe to unplug',
      BatteryChargingState.noBattery => 'Running on external power',
      BatteryChargingState.discharging => battery?.estimatedRuntime != null
          ? '${TelemetryFormatters.formatEstimatedRuntime(battery!.estimatedRuntime!)} est. left'
          : 'On battery • Measuring drain...',
      BatteryChargingState.unknown => 'Telemetry pending',
    };

    final drainSuffix = (chargingState == BatteryChargingState.discharging &&
            battery?.drainRatePercentPerHour != null)
        ? ' • ${battery!.drainRatePercentPerHour!.toStringAsFixed(1)}%/hr'
        : '';

    return ShadCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                isAcPower ? 'POWER' : 'BATTERY',
                style: AppTypography.sectionLabel(context),
              ),
              const Spacer(),
              ShadBadge.outline(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isAcPower
                          ? LucideIcons.plug
                          : (chargingState.isChargingOrFull
                              ? LucideIcons.zap
                              : LucideIcons.batteryMedium),
                      size: 12,
                      color: (isAcPower || chargingState.isChargingOrFull)
                          ? AppTokens.batteryHealthy
                          : accent,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      chargingState.label,
                      style: AppTypography.ui(
                        size: 11,
                        weight: FontWeight.w500,
                        color: cs.foreground,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                status == null ? '--%' : (isAcPower ? 'AC' : '$pct%'),
                key: const Key('hero_battery_percentage'),
                style: AppTypography.mono(
                  size: 46,
                  weight: FontWeight.w600,
                  color: cs.foreground,
                  letterSpacing: -1.5,
                  height: 1.05,
                ),
              ),
              const Spacer(),
              CarrierBadge(carrier: state.effectiveCarrier),
            ],
          ),
          if (!isAcPower) ...[
            const SizedBox(height: AppTokens.space16),
            BatteryGaugeBar(percentage: status == null ? 0 : pct),
          ],
          const SizedBox(height: AppTokens.space12),
          Row(
            children: [
              Icon(
                (isAcPower || chargingState.isChargingOrFull)
                    ? LucideIcons.plugZap
                    : LucideIcons.clock,
                size: 13,
                color: cs.mutedForeground,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '$runtimeText$drainSuffix',
                  style: AppTypography.mono(
                    size: 12,
                    color: cs.mutedForeground,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDataBalanceBentoCard(
    BuildContext context,
    WidgetRef ref,
    MiFiAppState state,
    CarrierType carrier,
  ) {
    final cs = ShadTheme.of(context).colorScheme;
    final balance = state.latestBalance;

    final primaryValue = balance == null
        ? '--'
        : balance.mainDataMb != null
            ? TelemetryFormatters.formatDataMb(balance.mainDataMb!)
            : (balance.isUnparsed ? 'Raw SMS' : '--');

    final subtitle = balance == null
        ? 'Tap refresh to sync'
        : balance.expiryLabel != null
            ? 'Exp ${balance.expiryLabel}'
            : 'Updated ${TelemetryFormatters.formatRelativeTime(balance.syncedAt)}';

    return GestureDetector(
      onTap: () => context.go('/balances'),
      child: ShadCard(
        padding: const EdgeInsets.all(AppTokens.space12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('DATA LEFT', style: AppTypography.sectionLabel(context)),
                const Spacer(),
                GestureDetector(
                  onTap: state.isRefreshingBalance
                      ? null
                      : () async {
                          HapticFeedback.lightImpact();
                          final res = await ref
                              .read(mifiControllerProvider.notifier)
                              .syncBalance(activeRefresh: true);
                          if (!context.mounted) return;
                          ShadToaster.of(context).show(
                            ShadToast(
                              title: Text(
                                res.ok ? 'Balance Synced' : 'Balance Sync Failed',
                              ),
                              description: Text(res.message),
                            ),
                          );
                        },
                  child: state.isRefreshingBalance
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: cs.mutedForeground,
                          ),
                        )
                      : Icon(
                          LucideIcons.refreshCw,
                          size: 14,
                          color: cs.mutedForeground,
                        ),
                ),
              ],
            ),
            const SizedBox(height: AppTokens.space12),
            Text(
              primaryValue,
              key: const Key('bento_data_balance'),
              style: AppTypography.mono(
                size: 22,
                weight: FontWeight.w600,
                color: cs.foreground,
                letterSpacing: -0.5,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: AppTokens.space4),
            Text(
              subtitle,
              style: AppTypography.mono(
                size: 11,
                color: cs.mutedForeground,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (balance?.bonusDataMb != null) ...[
              const SizedBox(height: AppTokens.space8),
              Text(
                '+${TelemetryFormatters.formatDataMb(balance!.bonusDataMb!)} bonus',
                style: AppTypography.mono(
                  size: 11,
                  color: AppTokens.batteryHealthy,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildNetworkClientsBentoCard(
    BuildContext context,
    MiFiAppState state,
  ) {
    final cs = ShadTheme.of(context).colorScheme;
    final status = state.status;
    final gen = status?.signal.networkGeneration.badgeLabel ?? '--';
    final bars = status?.signal.bars ?? 0;
    final rsrp = status?.signal.rsrpDbm;
    final clients = status?.connectedClientsCount ?? 0;

    return GestureDetector(
      onTap: () => context.go('/devices'),
      child: ShadCard(
        padding: const EdgeInsets.all(AppTokens.space12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('NETWORK', style: AppTypography.sectionLabel(context)),
                const Spacer(),
                ShadBadge.secondary(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  child: Text(
                    gen,
                    style: AppTypography.mono(
                      size: 10.5,
                      weight: FontWeight.w600,
                      color: cs.secondaryForeground,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppTokens.space12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                SignalBarsGraphic(bars: bars, maxHeight: 22),
                const SizedBox(width: 10),
                Text(
                  rsrp != null ? '$rsrp dBm' : '$bars/5 bars',
                  style: AppTypography.mono(
                    size: 12,
                    color: cs.mutedForeground,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppTokens.space12),
            Row(
              children: [
                Icon(
                  LucideIcons.laptop,
                  size: 13,
                  color: cs.mutedForeground,
                ),
                const SizedBox(width: 6),
                Text(
                  clients == 1 ? '1 client' : '$clients clients',
                  style: AppTypography.mono(
                    size: 12,
                    weight: FontWeight.w500,
                    color: cs.foreground,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSessionDetailsCard(
    BuildContext context, {
    required MiFiProfile profile,
    required dynamic status,
    required dynamic balance,
  }) {
    return ShadCard(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space16,
        vertical: AppTokens.space12,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 6),
            child: Text(
              'SESSION TELEMETRY',
              style: AppTypography.sectionLabel(context),
            ),
          ),
          MetricKeyValueRow(
            icon: LucideIcons.arrowDownToLine,
            label: 'Session Download',
            value: status == null
                ? '--'
                : TelemetryFormatters.formatBytes(
                    status.sessionDownloadBytes as int,
                  ),
          ),
          const ShadSeparator.horizontal(),
          MetricKeyValueRow(
            icon: LucideIcons.arrowUpFromLine,
            label: 'Session Upload',
            value: status == null
                ? '--'
                : TelemetryFormatters.formatBytes(
                    status.sessionUploadBytes as int,
                  ),
          ),
          const ShadSeparator.horizontal(),
          MetricKeyValueRow(
            icon: LucideIcons.wallet,
            label: 'Airtime Balance',
            value: balance?.airtimeNaira != null
                ? TelemetryFormatters.formatNaira(balance.airtimeNaira as double)
                : '--',
          ),
          const ShadSeparator.horizontal(),
          MetricKeyValueRow(
            icon: LucideIcons.network,
            label: 'Gateway IP',
            value: profile.gatewayIp,
          ),
          const ShadSeparator.horizontal(),
          MetricKeyValueRow(
            icon: LucideIcons.history,
            label: 'Last Synced',
            value: status == null
                ? 'Never'
                : TelemetryFormatters.formatRelativeTime(
                    status.fetchedAt as DateTime,
                  ),
          ),
        ],
      ),
    );
  }

  void _showProfileSwitcherSheet(
    BuildContext context,
    WidgetRef ref,
    MiFiAppState state,
  ) {
    final cs = ShadTheme.of(context).colorScheme;

    showShadSheet<void>(
      context: context,
      side: ShadSheetSide.bottom,
      builder: (sheetCtx) {
        return ShadSheet(
          title: const Text('MiFi Profiles'),
          description: const Text('Switch active router or add a new device.'),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppTokens.space12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final p in state.profiles) ...[
                  GestureDetector(
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      ref
                          .read(mifiControllerProvider.notifier)
                          .switchProfile(p.id);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: p.id == state.activeProfile?.id
                            ? cs.muted
                            : cs.card,
                        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
                        border: Border.all(
                          color: p.id == state.activeProfile?.id
                              ? cs.foreground
                              : cs.border,
                        ),
                      ),
                      child: Row(
                        children: [
                          CarrierDot(carrier: p.carrier),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  p.name,
                                  style: AppTypography.ui(
                                    size: 14,
                                    weight: FontWeight.w500,
                                    color: cs.foreground,
                                  ),
                                ),
                                Text(
                                  '${p.ssid} • ${p.gatewayIp}',
                                  style: AppTypography.mono(
                                    size: 11.5,
                                    color: cs.mutedForeground,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (p.id == state.activeProfile?.id)
                            Icon(
                              LucideIcons.check,
                              size: 16,
                              color: cs.foreground,
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: AppTokens.space8),
                ShadButton.outline(
                  onPressed: () {
                    Navigator.of(sheetCtx).pop();
                    context.push('/onboarding');
                  },
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.plus, size: 15),
                      SizedBox(width: 8),
                      Text('Add MiFi Profile'),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
