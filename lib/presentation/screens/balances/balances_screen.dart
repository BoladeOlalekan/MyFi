import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../core/constants/carrier_constants.dart';
import '../../../core/utils/formatters.dart';
import '../../../domain/entities/data_balance.dart';
import '../../../domain/entities/sms_message.dart';
import '../../providers/app_providers.dart';
import '../../theme/app_theme.dart';
import '../../widgets/telemetry_widgets.dart';

/// FR-06: On-Demand Carrier Balance, Historical Log, and Filtered MiFi SMS Inbox.
class BalancesScreen extends ConsumerStatefulWidget {
  const BalancesScreen({super.key});

  @override
  ConsumerState<BalancesScreen> createState() => _BalancesScreenState();
}

class _BalancesScreenState extends ConsumerState<BalancesScreen> {
  String _selectedTab = 'sms';

  Future<void> _triggerSync({required bool active}) async {
    HapticFeedback.lightImpact();
    final res = await ref
        .read(mifiControllerProvider.notifier)
        .syncBalance(activeRefresh: active);
    if (!mounted) return;
    ShadToaster.of(context).show(
      ShadToast(
        title: Text(res.ok ? 'Carrier Balance' : 'Sync Issue'),
        description: Text(res.message),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    final state = ref.watch(mifiControllerProvider);
    final profile = state.activeProfile;
    final balance = state.latestBalance;
    final carrier = state.effectiveCarrier;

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
              // Header
              Row(
                children: [
                  Text('Balances', style: AppTypography.screenTitle(context)),
                  const Spacer(),
                  CarrierBadge(carrier: carrier),
                ],
              ),
              const SizedBox(height: AppTokens.space16),

              if (state.balanceErrorMessage != null) ...[
                InlineNoticeBanner(
                  message: state.balanceErrorMessage!,
                  isError: true,
                ),
                const SizedBox(height: AppTokens.space12),
              ],

              // Primary Balance Summary Card
              _buildBalanceHeroCard(context, state, balance, carrier),
              const SizedBox(height: AppTokens.space12),

              // Action Buttons Row (USSD Active Refresh + Passive SMS Scrape)
              Row(
                children: [
                  Expanded(
                    child: ShadButton(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      onPressed: (state.isRefreshingBalance || profile == null)
                          ? null
                          : () => _triggerSync(active: true),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.refreshCw,
                            size: 14,
                            color: cs.primaryForeground,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              state.isRefreshingBalance
                                  ? 'Querying...'
                                  : 'Refresh Balance',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: AppTokens.space8),
                  ShadButton.outline(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    onPressed: (state.isRefreshingBalance || profile == null)
                        ? null
                        : () => _triggerSync(active: false),
                    child: const Text('SMS'),
                  ),
                ],
              ),

              const SizedBox(height: AppTokens.space8),
              Text(
                _ussdHint(carrier),
                style: AppTypography.mono(size: 11, color: cs.mutedForeground),
              ),

              const SizedBox(height: AppTokens.space24),

              // Tabs: Carrier SMS Inbox vs Balance History
              ShadTabs<String>(
                value: _selectedTab,
                onChanged: (val) => setState(() => _selectedTab = val),
                tabs: [
                  ShadTab(
                    value: 'sms',
                    content: Padding(
                      padding: const EdgeInsets.only(top: AppTokens.space12),
                      child: _buildSmsList(context, state.carrierSms),
                    ),
                    child: Text('SMS (${state.carrierSms.length})'),
                  ),
                  ShadTab(
                    value: 'history',
                    content: Padding(
                      padding: const EdgeInsets.only(top: AppTokens.space12),
                      child: _buildHistoryList(context, state.balanceHistory),
                    ),
                    child: Text('History (${state.balanceHistory.length})'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBalanceHeroCard(
    BuildContext context,
    MiFiAppState state,
    DataBalance? balance,
    CarrierType carrier,
  ) {
    final cs = ShadTheme.of(context).colorScheme;

    if (balance == null) {
      return StatusEmptyCard(
        icon: LucideIcons.database,
        title: 'No balance synced yet',
        description:
            'Tap Refresh Balance to query ${carrier.displayName} via your MiFi, or read existing carrier SMS messages.',
      );
    }

    // Graceful Parsing Fallback Card (Section 6.2)
    if (balance.isUnparsed) {
      return ShadCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text('RAW CARRIER REPLY',
                    style: AppTypography.sectionLabel(context)),
                const Spacer(),
                ShadBadge.outline(
                  child: Text(
                    'Unparsed',
                    style: AppTypography.mono(
                      size: 10.5,
                      color: AppTokens.batteryWarning,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppTokens.space12),
            Text(
              balance.rawText,
              style: AppTypography.ui(
                size: 13.5,
                color: cs.foreground,
                height: 1.5,
              ),
            ),
            const SizedBox(height: AppTokens.space12),
            Text(
              'Synced ${TelemetryFormatters.formatRelativeTime(balance.syncedAt)} via ${balance.source.label}',
              style: AppTypography.mono(size: 11, color: cs.mutedForeground),
            ),
          ],
        ),
      );
    }

    return ShadCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                balance.planName?.toUpperCase() ?? 'ACTIVE DATA BALANCE',
                style: AppTypography.sectionLabel(context),
              ),
              const Spacer(),
              ShadBadge.secondary(
                child: Text(
                  balance.source.label,
                  style: AppTypography.mono(
                    size: 10.5,
                    color: cs.secondaryForeground,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.space8),
          Text(
            balance.mainDataMb != null
                ? TelemetryFormatters.formatDataMb(balance.mainDataMb!)
                : '--',
            style: AppTypography.mono(
              size: 36,
              weight: FontWeight.w600,
              color: cs.foreground,
              letterSpacing: -1.0,
            ),
          ),
          const SizedBox(height: AppTokens.space12),
          const ShadSeparator.horizontal(),
          MetricKeyValueRow(
            label: 'Bonus Data',
            value: balance.bonusDataMb != null
                ? TelemetryFormatters.formatDataMb(balance.bonusDataMb!)
                : '0 MB',
            valueColor: balance.bonusDataMb != null
                ? AppTokens.batteryHealthy
                : cs.mutedForeground,
          ),
          const ShadSeparator.horizontal(),
          MetricKeyValueRow(
            label: 'Airtime',
            value: balance.airtimeNaira != null
                ? TelemetryFormatters.formatNaira(balance.airtimeNaira!)
                : '--',
          ),
          const ShadSeparator.horizontal(),
          MetricKeyValueRow(
            label: 'Expiry',
            value: balance.expiryLabel ?? 'Not specified',
          ),
          const ShadSeparator.horizontal(),
          MetricKeyValueRow(
            label: 'Last Updated',
            value: TelemetryFormatters.formatRelativeTime(balance.syncedAt),
          ),
        ],
      ),
    );
  }

  Widget _buildSmsList(BuildContext context, List<SmsMessage> messages) {
    final cs = ShadTheme.of(context).colorScheme;
    if (messages.isEmpty) {
      return const StatusEmptyCard(
        icon: LucideIcons.messageSquare,
        title: 'No carrier SMS messages',
        description:
            'Carrier balance notifications from MTN, Airtel, or Glo stored on your MiFi SIM will appear here.',
      );
    }

    return Column(
      children: [
        for (final msg in messages) ...[
          ShadCard(
            padding: const EdgeInsets.all(AppTokens.space12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    ShadBadge.outline(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      child: Text(
                        msg.sender,
                        style: AppTypography.mono(
                          size: 11,
                          weight: FontWeight.w500,
                          color: cs.foreground,
                        ),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      TelemetryFormatters.formatRelativeTime(msg.receivedAt),
                      style: AppTypography.mono(
                        size: 11,
                        color: cs.mutedForeground,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppTokens.space8),
                Text(
                  msg.body,
                  style: AppTypography.ui(
                    size: 13,
                    color: cs.foreground,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppTokens.space8),
        ],
      ],
    );
  }

  Widget _buildHistoryList(BuildContext context, List<DataBalance> history) {
    final cs = ShadTheme.of(context).colorScheme;
    if (history.isEmpty) {
      return const StatusEmptyCard(
        icon: LucideIcons.history,
        title: 'No balance history yet',
        description:
            'Each passive SMS sync or active USSD refresh records a timestamped balance snapshot.',
      );
    }

    return ShadCard(
      padding: const EdgeInsets.symmetric(
        horizontal: AppTokens.space16,
        vertical: AppTokens.space8,
      ),
      child: Column(
        children: [
          for (var i = 0; i < history.length; i++) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  CarrierDot(carrier: history[i].carrier, size: 7),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          history[i].mainDataMb != null
                              ? TelemetryFormatters.formatDataMb(
                                  history[i].mainDataMb!,
                                )
                              : (history[i].isUnparsed
                                  ? 'Unparsed reply'
                                  : '--'),
                          style: AppTypography.mono(
                            size: 13.5,
                            weight: FontWeight.w600,
                            color: cs.foreground,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${history[i].source.label} • ${TelemetryFormatters.formatRelativeTime(history[i].syncedAt)}',
                          style: AppTypography.mono(
                            size: 11,
                            color: cs.mutedForeground,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (history[i].airtimeNaira != null)
                    Text(
                      TelemetryFormatters.formatNaira(history[i].airtimeNaira!),
                      style: AppTypography.mono(
                        size: 12,
                        color: cs.mutedForeground,
                      ),
                    ),
                ],
              ),
            ),
            if (i < history.length - 1) const ShadSeparator.horizontal(),
          ],
        ],
      ),
    );
  }

  String _ussdHint(CarrierType carrier) {
    final ussd = carrier.primaryDataUssd;
    final sms = carrier.smsBalanceTrigger;
    if (ussd == null && sms == null) {
      return 'Passive SMS inbox balance & usage alert parsing';
    }
    if (sms != null) {
      return 'USSD ${ussd ?? '*323#'} • Automatic SMS fallback: "${sms.body}" -> ${sms.recipient}';
    }
    return 'USSD $ussd • Passive SMS inbox fallback';
  }
}
