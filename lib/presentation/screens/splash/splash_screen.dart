import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../../providers/app_providers.dart';
import '../../theme/app_theme.dart';
import '../../widgets/myfi_logo_mark.dart';

/// Branded cold-start splash screen faithfully matching the MyFi Stitch design.
///
/// Displays the 96x96 framed MyFi logo mark, "MyFi" display title,
/// "Portable router telemetry" subtitle, and a subtle scan line while the app
/// completes initialization before transitioning into Onboarding or Dashboard.
class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _scanController;
  Timer? _minDisplayTimer;
  bool _minTimeElapsed = false;
  bool _navigated = false;

  @override
  void initState() {
    super.initState();
    _scanController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat();

    _minDisplayTimer = Timer(const Duration(milliseconds: 900), () {
      if (!mounted) return;
      _minTimeElapsed = true;
      _tryNavigate();
    });
  }

  @override
  void dispose() {
    _minDisplayTimer?.cancel();
    _scanController.dispose();
    super.dispose();
  }

  void _tryNavigate() {
    if (_navigated || !_minTimeElapsed || !mounted) return;
    final state = ref.read(mifiControllerProvider);
    if (!state.isInitialized) return;
    _navigated = true;
    context.go(state.hasProfiles ? '/dashboard' : '/onboarding');
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(
      mifiControllerProvider.select((s) => s.isInitialized),
      (_, isInit) {
        if (isInit) _tryNavigate();
      },
    );

    final cs = ShadTheme.of(context).colorScheme;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);

    return Scaffold(
      backgroundColor: cs.background,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTokens.screenPaddingH,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // 96x96 rounded-xl container with 1px hairline border + 56x56 logo mark
                Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    color: cs.card,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: cs.border, width: 1),
                  ),
                  child: const Center(
                    child: MyFiLogoMark(size: 56),
                  ),
                ),
                const SizedBox(height: AppTokens.space16),
                Text(
                  'MyFi',
                  style: AppTypography.ui(
                    size: 32,
                    weight: FontWeight.w600,
                    color: cs.foreground,
                    letterSpacing: -0.96,
                    height: 36 / 32,
                  ),
                ),
                const SizedBox(height: AppTokens.space4),
                Text(
                  'Portable router telemetry',
                  textAlign: TextAlign.center,
                  style: AppTypography.ui(
                    size: 14,
                    weight: FontWeight.w400,
                    color: cs.mutedForeground,
                    height: 20 / 14,
                  ),
                ),
                const SizedBox(height: AppTokens.space24),
                // Subtle precision telemetry scan indicator (matches Stitch @keyframes myfi-scan)
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: SizedBox(
                    width: 72,
                    height: 2,
                    child: ColoredBox(
                      color: cs.border,
                      child: reducedMotion
                          ? const ColoredBox(color: AppTokens.batteryHealthy)
                          : AnimatedBuilder(
                              animation: _scanController,
                              builder: (context, child) {
                                final t = Curves.easeInOutCubic
                                    .transform(_scanController.value);
                                final dx = -1.0 + (3.2 * t);
                                return FractionalTranslation(
                                  translation: Offset(dx, 0),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Container(
                                      width: 28,
                                      height: 2,
                                      decoration: BoxDecoration(
                                        color: AppTokens.batteryHealthy,
                                        borderRadius: BorderRadius.circular(999),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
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
