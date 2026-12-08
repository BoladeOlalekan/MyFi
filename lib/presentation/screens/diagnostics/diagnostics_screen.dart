import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../../core/utils/debug_logger.dart';
import '../../../core/utils/formatters.dart';
import '../../../domain/entities/diagnostic_entry.dart';
import '../../providers/app_providers.dart';
import '../../theme/app_theme.dart';
import '../../widgets/telemetry_widgets.dart';

/// FR-10: Advanced Firmware Diagnostic & Redacted Debug Console.
///
/// Allows testing raw local gateway probes and copying a redacted JSON report
/// (all passwords, cookies, and verification tokens stripped) for firmware support.
class DiagnosticsScreen extends ConsumerStatefulWidget {
  const DiagnosticsScreen({super.key});

  @override
  ConsumerState<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends ConsumerState<DiagnosticsScreen> {
  bool _runningProbe = false;

  Future<void> _runProbe() async {
    HapticFeedback.lightImpact();
    setState(() => _runningProbe = true);
    await ref.read(mifiControllerProvider.notifier).runDiagnosticProbe();
    if (!mounted) return;
    setState(() => _runningProbe = false);
  }

  Future<void> _copyReport() async {
    final report = ref
        .read(mifiControllerProvider.notifier)
        .buildRedactedDiagnosticReport();
    await Clipboard.setData(ClipboardData(text: report));
    if (!mounted) return;
    ShadToaster.of(context).show(
      const ShadToast(
        title: Text('Diagnostic Report Copied'),
        description: Text(
          'Redacted JSON report copied to clipboard (passwords & tokens stripped).',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    final state = ref.watch(mifiControllerProvider);

    return Scaffold(
      backgroundColor: cs.background,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            AppTokens.screenPaddingH,
            AppTokens.space12,
            AppTokens.screenPaddingH,
            AppTokens.space24,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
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
                  const SizedBox(width: 6),
                  Text('Diagnostics', style: AppTypography.screenTitle(context)),
                  const Spacer(),
                  ShadBadge.outline(
                    child: Text(
                      'REDACTED',
                      style: AppTypography.mono(
                        size: 10,
                        color: cs.mutedForeground,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.space16),

              Row(
                children: [
                  Expanded(
                    child: ShadButton(
                      onPressed: _runningProbe ? null : _runProbe,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.activity,
                            size: 14,
                            color: cs.primaryForeground,
                          ),
                          const SizedBox(width: 8),
                          Text(_runningProbe ? 'Probing...' : 'Run Gateway Probe'),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: AppTokens.space8),
                  ShadButton.outline(
                    onPressed: _copyReport,
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(LucideIcons.copy, size: 14),
                        SizedBox(width: 6),
                        Text('Export JSON'),
                      ],
                    ),
                  ),
                ],
              ),

              const SizedBox(height: AppTokens.space16),

              if (state.lastProbeOutput != null) ...[
                Text(
                  'LAST SANITIZED PROBE OUTPUT',
                  style: AppTypography.sectionLabel(context),
                ),
                const SizedBox(height: AppTokens.space8),
                ShadCard(
                  padding: const EdgeInsets.all(AppTokens.space12),
                  child: SelectableText(
                    state.lastProbeOutput!,
                    style: AppTypography.mono(
                      size: 11,
                      color: cs.foreground,
                      height: 1.45,
                    ),
                  ),
                ),
                const SizedBox(height: AppTokens.space16),
              ],

              ValueListenableBuilder<int>(
                valueListenable: MyFiLog.revision,
                builder: (context, _, __) {
                  final liveLines = MyFiLog.recentLines;
                  if (liveLines.isEmpty) return const SizedBox.shrink();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Text(
                            'LIVE PROBE LOG (${liveLines.length})',
                            style: AppTypography.sectionLabel(context),
                          ),
                          const Spacer(),
                          ShadButton.ghost(
                            size: ShadButtonSize.sm,
                            onPressed: MyFiLog.clear,
                            child: const Text('Clear'),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppTokens.space8),
                      ShadCard(
                        padding: const EdgeInsets.all(AppTokens.space12),
                        child: SelectableText(
                          liveLines.join('\n'),
                          style: AppTypography.mono(
                            size: 10.5,
                            color: cs.foreground,
                            height: 1.45,
                          ),
                        ),
                      ),
                      const SizedBox(height: AppTokens.space16),
                    ],
                  );
                },
              ),

              Row(
                children: [
                  Text(
                    'EVENT CONSOLE (${state.diagnosticLogs.length})',
                    style: AppTypography.sectionLabel(context),
                  ),
                  const Spacer(),
                  if (state.diagnosticLogs.isNotEmpty)
                    ShadButton.ghost(
                      size: ShadButtonSize.sm,
                      onPressed: () => ref
                          .read(mifiControllerProvider.notifier)
                          .clearDiagnostics(),
                      child: const Text('Clear'),
                    ),
                ],
              ),
              const SizedBox(height: AppTokens.space8),

              if (state.diagnosticLogs.isEmpty)
                const StatusEmptyCard(
                  icon: LucideIcons.terminal,
                  title: 'No diagnostic events',
                  description:
                      'Run a gateway probe or refresh telemetry to inspect sanitized firmware interactions.',
                )
              else
                ShadCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppTokens.space12,
                    vertical: AppTokens.space8,
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < state.diagnosticLogs.length; i++) ...[
                        _DiagnosticRow(entry: state.diagnosticLogs[i]),
                        if (i < state.diagnosticLogs.length - 1)
                          const ShadSeparator.horizontal(),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DiagnosticRow extends StatelessWidget {
  const _DiagnosticRow({required this.entry});

  final DiagnosticEntry entry;

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    final dotColor = switch (entry.severity) {
      DiagnosticSeverity.success => AppTokens.batteryHealthy,
      DiagnosticSeverity.warning => AppTokens.batteryWarning,
      DiagnosticSeverity.error => AppTokens.batteryCritical,
      DiagnosticSeverity.info => cs.mutedForeground,
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                entry.category.toUpperCase(),
                style: AppTypography.mono(
                  size: 10.5,
                  weight: FontWeight.w600,
                  color: cs.mutedForeground,
                ),
              ),
              const Spacer(),
              Text(
                TelemetryFormatters.formatRelativeTime(entry.timestamp),
                style: AppTypography.mono(
                  size: 10.5,
                  color: cs.mutedForeground,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            entry.message,
            style: AppTypography.ui(size: 12.5, color: cs.foreground),
          ),
          if (entry.payloadSnippet != null &&
              entry.payloadSnippet!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              entry.payloadSnippet!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.mono(size: 10.5, color: cs.mutedForeground),
            ),
          ],
        ],
      ),
    );
  }
}
