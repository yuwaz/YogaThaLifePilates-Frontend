import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../api_config.dart';
import 'secure_storage_service.dart';

enum StaffProfileRefreshResult {
  /// Server profile applied (or already identical) to the auth state.
  applied,

  /// No staff session, or the session changed while the request was in
  /// flight; nothing was touched.
  skipped,

  /// Token rejected by the server; the caller decides whether to sign out.
  unauthorized,

  /// Network/server failure or malformed body; local session kept as-is.
  unavailable,
}

List<String> parseStaffPermissions(dynamic raw) {
  if (raw is List) {
    return raw
        .map((e) => e.toString())
        .where((e) => e.trim().isNotEmpty)
        .toList();
  }
  if (raw is String && raw.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .map((e) => e.toString())
            .where((e) => e.trim().isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return [raw];
  }
  return const [];
}

List<int> parseAssignedSalonIds(dynamic raw) {
  if (raw is String && raw.trim().isNotEmpty) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) return parseAssignedSalonIds(decoded);
    } catch (_) {}
    return const [];
  }
  if (raw is! List) return const [];
  return raw
      .map((e) {
        if (e is int) return e;
        if (e is num) return e.toInt();
        return int.tryParse(e.toString());
      })
      .whereType<int>()
      .toList();
}

/// Parses the authoritative `isStudioOwner` field; anything other than an
/// explicit `true` resolves to false.
bool parseStudioOwnerFlag(dynamic raw) {
  if (raw is bool) return raw;
  if (raw is String) return raw.trim().toLowerCase() == 'true';
  return false;
}

class AuthState {
  final String? token;
  final String? role; // 'admin' or 'instructor'
  final List<int> assignedSalonIds;
  final List<String> permissions;

  /// Authoritative owner flag from the backend profile; false until the
  /// server asserts it (never inferred client-side).
  final bool isStudioOwner;
  final bool isLoading;
  final int sessionGeneration;
  final bool isSessionTransitioning;
  final String? error;

  const AuthState({
    this.token,
    this.role,
    this.assignedSalonIds = const [],
    this.permissions = const [],
    this.isStudioOwner = false,
    this.isLoading = false,
    this.sessionGeneration = 0,
    this.isSessionTransitioning = false,
    this.error,
  });

  AuthState copyWith({
    String? token,
    String? role,
    List<int>? assignedSalonIds,
    List<String>? permissions,
    bool? isStudioOwner,
    bool? isLoading,
    int? sessionGeneration,
    bool? isSessionTransitioning,
    String? error,
  }) {
    return AuthState(
      token: token ?? this.token,
      role: role ?? this.role,
      assignedSalonIds: assignedSalonIds ?? this.assignedSalonIds,
      permissions: permissions ?? this.permissions,
      isStudioOwner: isStudioOwner ?? this.isStudioOwner,
      isLoading: isLoading ?? this.isLoading,
      sessionGeneration: sessionGeneration ?? this.sessionGeneration,
      isSessionTransitioning:
          isSessionTransitioning ?? this.isSessionTransitioning,
      error: error,
    );
  }
}

class AuthNotifier extends StateNotifier<AuthState> {
  AuthNotifier() : super(const AuthState());

  void setLoading(bool loading) => state = state.copyWith(isLoading: loading);
  void setError(String? error) => state = state.copyWith(error: error);

  void beginSessionTransition() {
    state = state.copyWith(
      sessionGeneration: state.sessionGeneration + 1,
      isSessionTransitioning: true,
      error: null,
    );
  }

  void setAuth({
    required String token,
    required String role,
    required List<int> assignedSalonIds,
    required List<String> permissions,
    bool isStudioOwner = false,
  }) {
    state = AuthState(
      token: token,
      role: role,
      assignedSalonIds: assignedSalonIds,
      permissions: permissions,
      isStudioOwner: isStudioOwner,
      sessionGeneration: state.sessionGeneration + 1,
      isSessionTransitioning: false,
    );
  }

  /// Applies a freshly fetched profile (e.g. `/auth/me`) without starting a
  /// new session. Used when the owner changed this user's role/permissions
  /// while they were signed in. [isStudioOwner] is the server's authoritative
  /// flag; a missing field must be passed as false. No-op when nothing
  /// changed or no session.
  Future<void> applyRefreshedProfile({
    required String role,
    required List<int> assignedSalonIds,
    required List<String> permissions,
    required bool isStudioOwner,
  }) async {
    final token = state.token;
    final normalizedRole = role.trim();
    if (token == null || token.isEmpty || normalizedRole.isEmpty) return;
    final unchanged =
        state.role == normalizedRole &&
        state.isStudioOwner == isStudioOwner &&
        _sameList(state.assignedSalonIds, assignedSalonIds) &&
        _sameList(state.permissions, permissions);
    if (unchanged) return;
    state = state.copyWith(
      role: normalizedRole,
      assignedSalonIds: List<int>.unmodifiable(assignedSalonIds),
      permissions: List<String>.unmodifiable(permissions),
      isStudioOwner: isStudioOwner,
    );
    final storage = SecureStorageService();
    try {
      await storage.saveAuthData(token, normalizedRole, assignedSalonIds);
      await storage.savePermissions(permissions);
    } catch (_) {}
  }

  static bool _sameList<T>(List<T> a, List<T> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Refreshes role, permissions, salons and the authoritative
  /// `isStudioOwner` flag from `GET /auth/me`.
  ///
  /// Best-effort and non-destructive: offline or failing requests leave the
  /// restored session untouched. Ownership fails closed — the flag is only
  /// true when the server returns an explicit `isStudioOwner: true`.
  Future<StaffProfileRefreshResult> refreshProfileFromServer({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final token = state.token;
    if (token == null || token.isEmpty) {
      return StaffProfileRefreshResult.skipped;
    }
    final generation = state.sessionGeneration;

    try {
      final response = await http
          .get(
            Uri.parse('${ApiConfig.baseUrl}/auth/me'),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
          )
          .timeout(timeout);

      if (response.statusCode == 401) {
        return StaffProfileRefreshResult.unauthorized;
      }
      if (response.statusCode != 200) {
        return StaffProfileRefreshResult.unavailable;
      }

      final decoded = jsonDecode(response.body);
      if (decoded is! Map) return StaffProfileRefreshResult.unavailable;
      final role = decoded['role']?.toString().trim() ?? '';
      if (role.isEmpty) return StaffProfileRefreshResult.unavailable;

      // A logout/login raced the request: never apply a stale profile.
      if (state.sessionGeneration != generation || state.token != token) {
        return StaffProfileRefreshResult.skipped;
      }

      await applyRefreshedProfile(
        role: role,
        assignedSalonIds: parseAssignedSalonIds(decoded['assignedSalonIds']),
        permissions: parseStaffPermissions(decoded['permissions']),
        isStudioOwner: parseStudioOwnerFlag(decoded['isStudioOwner']),
      );
      return StaffProfileRefreshResult.applied;
    } catch (_) {
      return StaffProfileRefreshResult.unavailable;
    }
  }

  Future<void> logout() async {
    state = AuthState(
      sessionGeneration: state.sessionGeneration,
      isSessionTransitioning: false,
    );
    // Also clear permissions from secure storage
    final storage = SecureStorageService();
    await storage.savePermissions([]);
  }
}

final authProvider = StateNotifierProvider<AuthNotifier, AuthState>(
  (ref) => AuthNotifier(),
);
