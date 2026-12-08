import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../domain/entities/connected_client.dart';
import '../../providers/app_providers.dart';
import '../../theme/app_theme.dart';
import '../../widgets/telemetry_widgets.dart';

/// FR-07: Connected Wi-Fi Clients View (hostname, IP, MAC, total count).
class DevicesScreen extends ConsumerWidget {
  const DevicesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = ShadTheme.of(context).colorScheme;
    final state = ref.watch(mifiControllerProvider);
    final profile = state.activeProfile;
    final totalCount =
        state.status?.connectedClientsCount ?? state.connectedClients.length;

    return Scaffold(
      backgroundColor: cs.background,
      body: SafeArea(
        bottom: false,
        child: RefreshIndicator(
          color: cs.foreground,
          backgroundColor: cs.card,
          onRefresh: () async {
            HapticFeedback.lightImpact();
            await ref.read(mifiControllerProvider.notifier).refreshClients();
          },
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              AppTokens.screenPaddingH,
              AppTokens.space16,
              AppTokens.screenPaddingH,
              MediaQuery.paddingOf(context).bottom + 84,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text('Devices', style: AppTypography.screenTitle(context)),
                    const SizedBox(width: AppTokens.space8),
                    ShadBadge.secondary(
                      child: Text(
                        '$totalCount',
                        style: AppTypography.mono(
                          size: 11.5,
                          weight: FontWeight.w600,
                          color: cs.secondaryForeground,
                        ),
                      ),
                    ),
                    const Spacer(),
                    ShadButton.ghost(
                      size: ShadButtonSize.sm,
                      padding: const EdgeInsets.all(8),
                      onPressed: state.isLoadingClients
                          ? null
                          : () {
                              HapticFeedback.lightImpact();
                              ref
                                  .read(mifiControllerProvider.notifier)
                                  .refreshClients();
                            },
                      child: Icon(
                        LucideIcons.refreshCw,
                        size: 16,
                        color: cs.foreground,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppTokens.space4),
                Text(
                  profile == null
                      ? 'No active MiFi selected'
                      : 'Wi-Fi stations attached to ${profile.ssid}',
                  style: AppTypography.muted(context, size: 13),
                ),
                const SizedBox(height: AppTokens.space16),

                if (profile != null && !profile.hasCredentials)
                  StatusEmptyCard(
                    icon: LucideIcons.lock,
                    title: 'Admin login required',
                    description:
                        'Most MiFi routers hide the connected device list from unauthenticated clients. Add your admin password in Settings to inspect connected stations.',
                    actionLabel: 'Open Settings',
                    onAction: () => context.go('/settings'),
                  )
                else if (state.isLoadingClients &&
                    state.connectedClients.isEmpty)
                  const ShadCard(
                    child: Column(
                      children: [
                        TelemetrySkeleton(height: 44),
                        SizedBox(height: 12),
                        TelemetrySkeleton(height: 44),
                        SizedBox(height: 12),
                        TelemetrySkeleton(height: 44),
                      ],
                    ),
                  )
                else if (state.connectedClients.isEmpty)
                  StatusEmptyCard(
                    icon: LucideIcons.laptop,
                    title: 'No device details returned',
                    description: totalCount > 0
                        ? 'Router reports $totalCount connected device(s), but did not expose station hostnames.'
                        : 'Pull down to refresh connected Wi-Fi stations.',
                    actionLabel: 'Refresh',
                    onAction: () => ref
                        .read(mifiControllerProvider.notifier)
                        .refreshClients(),
                  )
                else
                  ShadCard(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppTokens.space16,
                      vertical: AppTokens.space8,
                    ),
                    child: Column(
                      children: [
                        for (var i = 0;
                            i < state.connectedClients.length;
                            i++) ...[
                          _ClientRow(client: state.connectedClients[i]),
                          if (i < state.connectedClients.length - 1)
                            const ShadSeparator.horizontal(),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ClientRow extends StatelessWidget {
  const _ClientRow({required this.client});

  final ConnectedClient client;

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    final durationLabel = client.connectedDurationSeconds != null
        ? _formatDuration(client.connectedDurationSeconds!)
        : null;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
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
              _pickIcon(client.displayName),
              size: 16,
              color: cs.foreground,
            ),
          ),
          const SizedBox(width: AppTokens.space12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        client.displayName,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.ui(
                          size: 14,
                          weight: FontWeight.w500,
                          color: cs.foreground,
                        ),
                      ),
                    ),
                    if (client.isCurrentDevice) ...[
                      const SizedBox(width: 8),
                      ShadBadge.outline(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        child: Text(
                          'This device',
                          style: AppTypography.ui(
                            size: 10,
                            color: cs.mutedForeground,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    if (client.ipAddress != null) client.ipAddress!,
                    client.macAddress.toUpperCase(),
                  ].join(' • '),
                  style: AppTypography.mono(
                    size: 11.5,
                    color: cs.mutedForeground,
                  ),
                ),
              ],
            ),
          ),
          if (durationLabel != null) ...[
            const SizedBox(width: 8),
            Text(
              durationLabel,
              style: AppTypography.mono(
                size: 11.5,
                color: cs.mutedForeground,
              ),
            ),
          ],
        ],
      ),
    );
  }

  IconData _pickIcon(String name) {
    final lower = name.toLowerCase();
    if (lower.contains('phone') ||
        lower.contains('pixel') ||
        lower.contains('galaxy') ||
        lower.contains('android')) {
      return LucideIcons.smartphone;
    }
    if (lower.contains('ipad') || lower.contains('tab')) {
      return LucideIcons.tablet;
    }
    return LucideIcons.laptop;
  }

  String _formatDuration(int seconds) {
    final dur = Duration(seconds: seconds);
    if (dur.inHours > 0) {
      return '${dur.inHours}h ${dur.inMinutes % 60}m';
    }
    return '${dur.inMinutes}m';
  }
}
