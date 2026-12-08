import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../core/constants/carrier_constants.dart';
import '../theme/app_theme.dart';

/// Subtle 8px semantic dot for Nigerian carrier identity (Section 8.2).
class CarrierDot extends StatelessWidget {
  const CarrierDot({super.key, required this.carrier, this.size = 8});

  final CarrierType carrier;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: AppTokens.carrierDotColor(carrier),
        shape: BoxShape.circle,
      ),
    );
  }
}

/// Muted outline badge with carrier identity dot (never a full-bleed banner).
class CarrierBadge extends StatelessWidget {
  const CarrierBadge({super.key, required this.carrier});

  final CarrierType carrier;

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    return ShadBadge.outline(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CarrierDot(carrier: carrier, size: 7),
          const SizedBox(width: 6),
          Text(
            carrier.displayName,
            style: AppTypography.ui(
              size: 11,
              weight: FontWeight.w500,
              color: cs.foreground,
            ),
          ),
        ],
      ),
    );
  }
}

/// Crisp live connection status indicator dot.
class ConnectionStatusDot extends StatelessWidget {
  const ConnectionStatusDot({
    super.key,
    required this.isOnline,
    this.isPolling = false,
  });

  final bool isOnline;
  final bool isPolling;

  @override
  Widget build(BuildContext context) {
    final color = isPolling
        ? AppTokens.batteryWarning
        : (isOnline ? AppTokens.batteryHealthy : AppTokens.batteryCritical);
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
      ),
    );
  }
}

/// Precision segmented battery gauge colored strictly by semantic battery health.
class BatteryGaugeBar extends StatelessWidget {
  const BatteryGaugeBar({
    super.key,
    required this.percentage,
    this.segments = 20,
    this.height = 10,
  });

  final int percentage;
  final int segments;
  final double height;

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    final clamped = percentage.clamp(0, 100);
    final activeCount = ((clamped / 100.0) * segments).round();
    final fillColor = AppTokens.batteryColor(clamped);

    return Row(
      children: List.generate(segments, (index) {
        final isActive = index < activeCount;
        return Expanded(
          child: Container(
            height: height,
            margin: EdgeInsets.only(right: index == segments - 1 ? 0 : 3),
            decoration: BoxDecoration(
              color: isActive ? fillColor : cs.muted,
              borderRadius: BorderRadius.circular(2.5),
            ),
          ),
        );
      }),
    );
  }
}

/// Clean 5-bar cellular signal indicator without gradients or clutter.
class SignalBarsGraphic extends StatelessWidget {
  const SignalBarsGraphic({
    super.key,
    required this.bars,
    this.maxBars = 5,
    this.barWidth = 4,
    this.maxHeight = 20,
  });

  final int bars;
  final int maxBars;
  final double barWidth;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    final clamped = bars.clamp(0, maxBars);
    final activeColor = clamped >= 3
        ? cs.foreground
        : (clamped >= 2 ? AppTokens.batteryWarning : AppTokens.batteryCritical);

    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: List.generate(maxBars, (index) {
        final fraction = (index + 1) / maxBars;
        final h = (maxHeight * (0.32 + 0.68 * fraction)).clamp(5.0, maxHeight);
        final isActive = index < clamped;
        return Container(
          width: barWidth,
          height: h,
          margin: EdgeInsets.only(right: index == maxBars - 1 ? 0 : 3),
          decoration: BoxDecoration(
            color: isActive ? activeColor : cs.border,
            borderRadius: BorderRadius.circular(1.5),
          ),
        );
      }),
    );
  }
}

/// Compact key-value telemetry row designed to sit between [ShadSeparator] lines.
class MetricKeyValueRow extends StatelessWidget {
  const MetricKeyValueRow({
    super.key,
    required this.label,
    required this.value,
    this.icon,
    this.valueColor,
    this.trailing,
  });

  final String label;
  final String value;
  final IconData? icon;
  final Color? valueColor;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 15, color: cs.mutedForeground),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Text(
              label,
              style: AppTypography.ui(
                size: 13,
                color: cs.mutedForeground,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 12),
          Text(
            value,
            style: AppTypography.mono(
              size: 13,
              weight: FontWeight.w500,
              color: valueColor ?? cs.foreground,
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing!,
          ],
        ],
      ),
    );
  }
}

/// Neutral surface skeleton block shown while initial polling runs.
class TelemetrySkeleton extends StatelessWidget {
  const TelemetrySkeleton({
    super.key,
    this.width = double.infinity,
    required this.height,
    this.radius = 6,
  });

  final double width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: cs.muted,
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// Calm, technical empty or off-network state card with one primary action.
class StatusEmptyCard extends StatelessWidget {
  const StatusEmptyCard({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String description;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    return ShadCard(
      padding: const EdgeInsets.all(AppTokens.space24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: cs.muted,
              borderRadius: BorderRadius.circular(AppTokens.radiusMd),
              border: Border.all(color: cs.border),
            ),
            child: Icon(icon, size: 18, color: cs.mutedForeground),
          ),
          const SizedBox(height: AppTokens.space12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: AppTypography.ui(
              size: 15,
              weight: FontWeight.w600,
              color: cs.foreground,
            ),
          ),
          const SizedBox(height: AppTokens.space4),
          Text(
            description,
            textAlign: TextAlign.center,
            style: AppTypography.ui(
              size: 13,
              color: cs.mutedForeground,
              height: 1.45,
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: AppTokens.space16),
            ShadButton(
              onPressed: onAction,
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}

/// Compact inline notice banner for off-network or error feedback.
class InlineNoticeBanner extends StatelessWidget {
  const InlineNoticeBanner({
    super.key,
    required this.message,
    this.isError = false,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final bool isError;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final cs = ShadTheme.of(context).colorScheme;
    final accent = isError ? AppTokens.batteryCritical : AppTokens.batteryWarning;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: cs.card,
        borderRadius: BorderRadius.circular(AppTokens.radiusMd),
        border: Border.all(color: accent.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(
            isError ? LucideIcons.circleAlert : LucideIcons.wifiOff,
            size: 16,
            color: accent,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: AppTypography.ui(
                size: 12.5,
                color: cs.foreground,
                height: 1.35,
              ),
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(width: 8),
            ShadButton.outline(
              size: ShadButtonSize.sm,
              onPressed: onAction,
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}
