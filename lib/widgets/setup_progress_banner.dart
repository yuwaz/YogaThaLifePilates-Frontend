import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/studio_setup_progress_provider.dart';
import '../theme/app_design_tokens.dart';

/// Localized label for a setup requirement key (fallback: the key itself).
String setupRequirementLabel(AppLocalizations? loc, String key) {
  const fallbacks = {
    'salons': 'Add a salon',
    'equipment': 'Add equipment',
    'memberTypes': 'Add a member type',
    'paymentMethods': 'Add a payment method',
    'lessonPackages': 'Add a lesson package',
    'teachingUsers': 'Add an instructor',
  };
  final l10nKey = 'setupRequirement${key[0].toUpperCase()}${key.substring(1)}';
  final translated = loc?.translate(l10nKey);
  if (translated != null && translated != l10nKey) return translated;
  return fallbacks[key] ?? key;
}

/// Whether the shared banner should render for this session/progress:
/// verified owner, progress loaded, setup incomplete, and the studio was not
/// created through the legacy wizard (existing studios are never prompted).
bool shouldShowSetupProgressBanner(
  AuthState auth,
  StudioSetupProgressState state,
) {
  final progress = state.progress;
  if (!auth.isStudioOwner || !state.hasProgress || progress == null) {
    return false;
  }
  return !progress.setupCompleted && !progress.legacyOnboardingCompleted;
}

/// Compact setup progress strip shown above the active tab on MainPage.
class SetupProgressBanner extends ConsumerWidget {
  /// Invoked with the current progress and the priority next requirement.
  final SetupContinueAction onContinue;

  const SetupProgressBanner({super.key, required this.onContinue});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authProvider);
    final state = ref.watch(studioSetupProgressProvider);
    if (!shouldShowSetupProgressBanner(auth, state)) {
      return const SizedBox.shrink();
    }
    final progress = state.progress!;
    final loc = AppLocalizations.of(context);
    final next = progress.nextMissingRequirement;
    final stepsDone =
        (loc?.translate('setupProgressStepsDone') ??
                '%done of %total steps done')
            .replaceAll('%done', '${progress.completedCount}')
            .replaceAll('%total', '${progress.totalCount}');
    final nextText = next == null
        ? null
        : (loc?.translate('setupProgressNextStep') ?? 'Next: %step').replaceAll(
            '%step',
            setupRequirementLabel(loc, next),
          );

    final button = ElevatedButton.icon(
      key: const ValueKey('setupProgressContinue'),
      style: AppButtonStyles.primary.copyWith(
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        ),
        minimumSize: const WidgetStatePropertyAll(Size(0, 40)),
      ),
      onPressed: () => onContinue(progress, next),
      icon: const Icon(Icons.arrow_forward, size: 16),
      label: Text(loc?.translate('continueSetup') ?? 'Continue Setup'),
    );

    return Material(
      key: const ValueKey('setupProgressBanner'),
      color: AppDesignTokens.surface,
      child: Container(
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: AppDesignTokens.border)),
        ),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 520;
            final info = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        loc?.translate('setupProgressBannerTitle') ??
                            'Studio setup',
                        style: AppTypography.bodyStrong,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      '${progress.completedCount}/${progress.totalCount} · ${progress.progressPercent}%',
                      key: const ValueKey('setupProgressCounts'),
                      style: AppTypography.caption,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    key: const ValueKey('setupProgressBar'),
                    value: progress.progressPercent / 100,
                    minHeight: 6,
                    backgroundColor: AppDesignTokens.backgroundSecondary,
                    color: AppDesignTokens.success,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  nextText ?? stepsDone,
                  key: const ValueKey('setupProgressNext'),
                  style: AppTypography.caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            );
            if (compact) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  info,
                  const SizedBox(height: 8),
                  Align(alignment: Alignment.centerRight, child: button),
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(child: info),
                const SizedBox(width: 16),
                button,
              ],
            );
          },
        ),
      ),
    );
  }
}
