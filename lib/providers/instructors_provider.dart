import '../api_config.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import '../models/instructor.dart' as model;
import '../utils/staff_access.dart';
import 'secure_storage_service.dart';
import 'subscription_enforcement_provider.dart';
import 'studio_setup_progress_provider.dart';

final instructorsProvider =
    StateNotifierProvider<InstructorsProvider, InstructorsState>(
      (ref) => InstructorsProvider(ref),
    );

class InstructorsState {
  final List<model.Instructor> instructors;
  final bool isLoading;
  final String? error;

  InstructorsState({
    required this.instructors,
    this.isLoading = false,
    this.error,
  });

  InstructorsState copyWith({
    List<model.Instructor>? instructors,
    bool? isLoading,
    String? error,
  }) {
    return InstructorsState(
      instructors: instructors ?? this.instructors,
      isLoading: isLoading ?? this.isLoading,
      error: error ?? this.error,
    );
  }
}

class InstructorsProvider extends StateNotifier<InstructorsState> {
  final Ref _ref;

  static String get _instructorsBaseUrl =>
      '${ApiConfig.baseUrl}/settings/users/instructors';
  static String get _usersBaseUrl => '${ApiConfig.baseUrl}/settings/users';
  final SecureStorageService _storage = SecureStorageService();
  final Future<String?> Function()? _tokenReader;

  InstructorsProvider(this._ref, {Future<String?> Function()? tokenReader})
    : _tokenReader = tokenReader,
      super(InstructorsState(instructors: [])) {
    fetchInstructors();
  }

  void _reportSignal(http.Response response) {
    reportSubscriptionEnforcementResponse(
      read: _ref.read,
      response: response,
      source: 'users',
    );
  }

  void _clearSignal() {
    clearSubscriptionEnforcementSignal(_ref.read);
  }

  void _markSetupProgressStale() => markSetupProgressStale(_ref.read);

  Future<Map<String, String>> _authHeaders() async {
    final token = await (_tokenReader?.call() ?? _storage.getToken());
    return {
      'Content-Type': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
  }

  /// Extracts a readable error from a failed response. The backend uses both
  /// `message` and `error` (e.g. `STUDIO_OWNER_REQUIRED`); bare 401/403
  /// responses carry no body, so the status is encoded for feedback mapping.
  static String describeFailure(http.Response response) {
    String? backendMsg;
    if (response.body.trim().isNotEmpty) {
      try {
        final resp = json.decode(response.body);
        if (resp is Map) {
          backendMsg = (resp['message'] ?? resp['error'])?.toString();
          final details = resp['details'];
          if (backendMsg == null && details is List && details.isNotEmpty) {
            final first = details.first;
            if (first is Map && first['message'] != null) {
              backendMsg = first['message'].toString();
            }
          }
        }
      } catch (_) {
        backendMsg = response.body;
      }
    }
    final trimmed = (backendMsg ?? '').trim();
    if (response.statusCode == 401 || response.statusCode == 403) {
      final prefix = response.statusCode == 401 ? 'Unauthorized' : 'Forbidden';
      return trimmed.isEmpty
          ? '$prefix (status code: ${response.statusCode})'
          : '$prefix (status code: ${response.statusCode}): $trimmed';
    }
    return trimmed.isEmpty
        ? 'Request failed (status code: ${response.statusCode})'
        : trimmed;
  }

  void _failWith(http.Response response) {
    _reportSignal(response);
    state = state.copyWith(isLoading: false, error: describeFailure(response));
  }

  Future<void> fetchInstructors() async {
    state = state.copyWith(isLoading: true, error: null);
    final url = _instructorsBaseUrl;
    print('[UsersProvider] fetchUsers URL: $url');
    try {
      final response = await http.get(
        Uri.parse(url),
        headers: await _authHeaders(),
      );
      print('[UsersProvider] fetchUsers status: ${response.statusCode}');
      if (response.statusCode == 200) {
        _clearSignal();
        final List<dynamic> data = json.decode(response.body);
        // The endpoint is authoritative for teaching eligibility (it also
        // returns the studio owner), so no role filtering happens here.
        final instructors = <model.Instructor>[];
        for (var i = 0; i < data.length; i++) {
          try {
            final user = data[i];
            final parsed = model.Instructor.fromJson(user);
            print(
              '[fetchInstructors] parsed object $i: ' +
                  parsed.runtimeType.toString(),
            );
            instructors.add(parsed);
          } catch (err) {
            print(
              '[fetchInstructors] ERROR parsing item $i: ' + err.toString(),
            );
          }
        }
        state = state.copyWith(
          instructors: instructors,
          isLoading: false,
          error: null,
        );
      } else if (response.statusCode == 403) {
        _reportSignal(response);
        state = state.copyWith(
          isLoading: false,
          error: 'Bu işlem için yetkiniz yok (403 Forbidden)',
        );
      } else {
        _reportSignal(response);
        state = state.copyWith(
          isLoading: false,
          error: 'Failed to load instructors: ${response.statusCode}',
        );
      }
    } catch (e) {
      print('[fetchInstructors] FATAL ERROR: ' + e.toString());
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  Future<void> addInstructor(model.Instructor instructor) async {
    state = state.copyWith(isLoading: true, error: null);
    try {
      final url = _usersBaseUrl;
      final body = buildStaffUserPayload(
        instructor,
        isCreate: true,
        includeRole: true,
      );
      print('Instructor create request url: $url');
      final response = await http.post(
        Uri.parse(url),
        headers: await _authHeaders(),
        body: json.encode(body),
      );
      print('Instructor create response status: ${response.statusCode}');
      if (response.statusCode == 201) {
        _clearSignal();
        _markSetupProgressStale();
        // Parse single object from response
        final data = json.decode(response.body);
        model.Instructor.fromJson(data);
        // Optionally, you could add created to state.instructors here, but to keep logic consistent, just refresh list
        await fetchInstructors();
      } else {
        _failWith(response);
      }
    } catch (e) {
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  /// Updates a staff user. [includeRole] is only true when the actor is the
  /// studio owner; otherwise the stored role is preserved by omitting it.
  Future<void> updateInstructor(
    model.Instructor instructor, {
    bool includeRole = false,
  }) async {
    state = state.copyWith(isLoading: true, error: null);
    try {
      final body = buildStaffUserPayload(
        instructor,
        isCreate: false,
        includeRole: includeRole,
      );
      final url = '$_usersBaseUrl/${instructor.id}';
      print('Instructor update request url: $url');
      final response = await http.put(
        Uri.parse(url),
        headers: await _authHeaders(),
        body: json.encode(body),
      );
      print('Instructor update response status: ${response.statusCode}');
      if (response.statusCode == 200) {
        _clearSignal();
        _markSetupProgressStale();
        await fetchInstructors();
      } else {
        _failWith(response);
      }
    } catch (e) {
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  Future<void> deleteInstructor(String token, String id) async {
    state = state.copyWith(isLoading: true, error: null);
    try {
      final url = Uri.parse('${ApiConfig.baseUrl}/settings/users/$id');
      print('Instructor delete request url: $url');
      final response = await http.delete(
        url,
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
      );
      print('Instructor delete response status: ${response.statusCode}');
      if (response.statusCode != 200 && response.statusCode != 204) {
        _reportSignal(response);
        throw Exception(
          'Failed to delete instructor: ${describeFailure(response)}',
        );
      }
      _clearSignal();
      _markSetupProgressStale();
      await fetchInstructors();
    } catch (e) {
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  Future<String?> getToken() =>
      _tokenReader != null ? _tokenReader() : _storage.getToken();

  /// Resets a staff password. Instructor accounts use the dedicated
  /// instructor endpoint; admin accounts (owner-only targets per backend)
  /// go through `PUT /settings/users/:id` with `newPassword`, since the
  /// instructor endpoint only matches `role: instructor`.
  Future<void> resetInstructorPassword({
    required String instructorId,
    required String newPassword,
    String role = 'instructor',
  }) async {
    state = state.copyWith(isLoading: true, error: null);
    try {
      final isAdminTarget = isStaffAdminRole(role);
      final url = isAdminTarget
          ? '$_usersBaseUrl/$instructorId'
          : '$_instructorsBaseUrl/$instructorId/password';
      final headers = await _authHeaders();
      final body = json.encode({'newPassword': newPassword});
      final response = isAdminTarget
          ? await http.put(Uri.parse(url), headers: headers, body: body)
          : await http.patch(Uri.parse(url), headers: headers, body: body);
      if (response.statusCode == 200 || response.statusCode == 204) {
        _clearSignal();
        state = state.copyWith(isLoading: false, error: null);
      } else {
        _failWith(response);
      }
    } catch (e) {
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  /// Fee-only update; the backend writes nothing else, so the studio owner
  /// keeps their `admin` role.
  Future<void> updateInstructorFees({
    required String instructorId,
    required double groupSessionFee,
    required double individualSessionFee,
  }) async {
    state = state.copyWith(isLoading: true, error: null);
    try {
      final url = '$_usersBaseUrl/$instructorId/fees';
      final response = await http.patch(
        Uri.parse(url),
        headers: await _authHeaders(),
        body: json.encode({
          'groupSessionFee': groupSessionFee,
          'individualSessionFee': individualSessionFee,
        }),
      );
      if (response.statusCode == 200 || response.statusCode == 204) {
        _clearSignal();
        await fetchInstructors();
      } else {
        _failWith(response);
      }
    } catch (e) {
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }
}
