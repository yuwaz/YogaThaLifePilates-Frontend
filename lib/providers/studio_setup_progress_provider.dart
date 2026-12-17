import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../api_config.dart';
import '../models/studio_setup_progress.dart';
import '../models/subscription_purchase_scope.dart';
import 'auth_provider.dart';
import 'subscription_enforcement_provider.dart' show ProviderReader;

enum StudioSetupProgressStatus { idle, loading, loaded, unavailable }

/// Setup progress for the authenticated studio. Purely informational: it
/// never gates navigation, and failures (offline, 401/403, 5xx, bad body)
/// leave the app fully usable with `unavailable`.
class StudioSetupProgressState {
  final StudioSetupProgressStatus status;
  final StudioSetupProgress? progress;
  final String? error;

  /// Identity the loaded data belongs to; stale data for another studio or
  /// session is never shown.
  final int? studioId;
  final int sessionGeneration;

  const StudioSetupProgressState({
    this.status = StudioSetupProgressStatus.idle,
    this.progress,
    this.error,
    this.studioId,
    this.sessionGeneration = 0,
  });

  bool get isLoading => status == StudioSetupProgressStatus.loading;
  bool get hasProgress =>
      status == StudioSetupProgressStatus.loaded && progress != null;

  StudioSetupProgressState copyWith({
    StudioSetupProgressStatus? status,
    StudioSetupProgress? progress,
    String? error,
    int? studioId,
    int? sessionGeneration,
    bool clearProgress = false,
  }) {
    return StudioSetupProgressState(
      status: status ?? this.status,
      progress: clearProgress ? null : (progress ?? this.progress),
      error: error,
      studioId: studioId ?? this.studioId,
      sessionGeneration: sessionGeneration ?? this.sessionGeneration,
    );
  }
}

/// Bumped after every successful mutation of a setup resource (salons,
/// equipment, member types, payment methods, lesson packages, staff). The
/// progress notifier listens and refetches once, coalescing bursts.
final setupProgressInvalidationProvider = StateProvider<int>((ref) => 0);

/// Signals that setup-relevant records changed. Call only on confirmed 2xx.
void markSetupProgressStale(ProviderReader read) {
  read(setupProgressInvalidationProvider.notifier).state++;
}

/// Handler invoked by the shared progress banner's "Continue setup" action.
/// Registered by the guided tour controller; null means "no tour yet" and
/// the caller falls back to plain navigation (never the legacy wizard).
typedef SetupContinueAction =
    void Function(StudioSetupProgress progress, String? nextRequirement);

final setupContinueActionProvider = StateProvider<SetupContinueAction?>(
  (ref) => null,
);

final studioSetupProgressProvider =
    StateNotifierProvider<
      StudioSetupProgressNotifier,
      StudioSetupProgressState
    >((ref) {
      final notifier = StudioSetupProgressNotifier(ref);
      // Any session change (logout, re-login, studio switch) drops the data.
      ref.listen<AuthState>(authProvider, (previous, next) {
        if (previous?.sessionGeneration != next.sessionGeneration ||
            previous?.token != next.token) {
          notifier.reset();
        }
      });
      ref.listen<int>(setupProgressInvalidationProvider, (_, _) {
        notifier.requestRefresh();
      });
      return notifier;
    });

class StudioSetupProgressNotifier
    extends StateNotifier<StudioSetupProgressState> {
  final Ref _ref;
  final Duration _timeout;
  int _requestSeq = 0;

  StudioSetupProgressNotifier(
    this._ref, {
    Duration timeout = const Duration(seconds: 8),
  }) : _timeout = timeout,
       super(const StudioSetupProgressState());

  static String get _url =>
      '${ApiConfig.baseUrl}/settings/studio/setup-progress';

  bool _inFlight = false;
  bool _refreshQueued = false;

  void reset() {
    _requestSeq++;
    _refreshQueued = false;
    state = const StudioSetupProgressState();
  }

  /// Invalidation path: refetch now, or queue exactly one follow-up when a
  /// request is already in flight so bursts of mutations cost one request.
  Future<void> requestRefresh() async {
    if (_inFlight) {
      _refreshQueued = true;
      return;
    }
    await fetch();
  }

  /// Fetches progress for the current session. Safe to call on every
  /// MainPage entry; superseded responses are discarded by sequence.
  Future<void> fetch() async {
    _inFlight = true;
    try {
      await _fetchOnce();
    } finally {
      _inFlight = false;
    }
    if (_refreshQueued && mounted) {
      _refreshQueued = false;
      await fetch();
    }
  }

  Future<void> _fetchOnce() async {
    final auth = _ref.read(authProvider);
    final token = auth.token;
    if (token == null || token.isEmpty) {
      reset();
      return;
    }
    final generation = auth.sessionGeneration;
    final tokenStudioId = parseSubscriptionPurchaseScopeIdentityFromAuthToken(
      token,
    )?.studioId;
    final seq = ++_requestSeq;

    state = state.copyWith(
      status: StudioSetupProgressStatus.loading,
      error: null,
      sessionGeneration: generation,
      studioId: tokenStudioId,
    );

    try {
      final response = await http
          .get(
            Uri.parse(_url),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
          )
          .timeout(_timeout);

      if (!mounted || seq != _requestSeq) return;
      if (_ref.read(authProvider).sessionGeneration != generation) return;

      if (response.statusCode != 200) {
        _markUnavailable('status ${response.statusCode}');
        return;
      }

      final parsed = StudioSetupProgress.tryFromJson(jsonDecode(response.body));
      if (parsed == null) {
        _markUnavailable('malformed response');
        return;
      }
      // Scope check: data for a different studio than the token is dropped.
      if (tokenStudioId != null && parsed.studioId != tokenStudioId) {
        _markUnavailable('studio mismatch');
        return;
      }

      state = StudioSetupProgressState(
        status: StudioSetupProgressStatus.loaded,
        progress: parsed,
        studioId: parsed.studioId,
        sessionGeneration: generation,
      );
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      _markUnavailable(e.toString());
    }
  }

  void _markUnavailable(String reason) {
    // Surfaced in debug builds only: an unavailable result hides the setup
    // banner, so the reason must be visible while testing.
    debugPrint('[SetupProgress] unavailable: $reason');
    state = state.copyWith(
      status: StudioSetupProgressStatus.unavailable,
      error: reason,
      clearProgress: true,
    );
  }
}
