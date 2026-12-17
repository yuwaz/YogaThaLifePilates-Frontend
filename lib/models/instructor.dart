import 'dart:convert';

class Instructor {
  final String id;
  final String username;
  final String password;
  final List<int> assignedSalonIds;
  final List<String> permissions;
  final double groupSessionFee;
  final double individualSessionFee;

  /// Backend role of the returned user; the studio owner is returned as `admin`.
  final String role;

  /// Explicit owner flag if the backend ever returns one; null when absent.
  final bool? isStudioOwner;

  Instructor({
    required this.id,
    required this.username,
    required this.password,
    required this.assignedSalonIds,
    required this.permissions,
    this.groupSessionFee = 0,
    this.individualSessionFee = 0,
    this.role = 'instructor',
    this.isStudioOwner,
  });

  bool get isAdmin => role == 'admin';

  Instructor copyWith({
    String? id,
    String? username,
    String? password,
    List<int>? assignedSalonIds,
    List<String>? permissions,
    double? groupSessionFee,
    double? individualSessionFee,
    String? role,
  }) {
    return Instructor(
      id: id ?? this.id,
      username: username ?? this.username,
      password: password ?? this.password,
      assignedSalonIds: assignedSalonIds ?? this.assignedSalonIds,
      permissions: permissions ?? this.permissions,
      groupSessionFee: groupSessionFee ?? this.groupSessionFee,
      individualSessionFee: individualSessionFee ?? this.individualSessionFee,
      role: role ?? this.role,
      isStudioOwner: isStudioOwner,
    );
  }

  /// Only the authoritative `isStudioOwner` key is honoured; absent → null,
  /// anything other than an explicit true → false.
  static bool? _parseOwnerFlag(Map<String, dynamic> json) {
    if (!json.containsKey('isStudioOwner')) return null;
    final raw = json['isStudioOwner'];
    if (raw is bool) return raw;
    if (raw is String) return raw.trim().toLowerCase() == 'true';
    return false;
  }

  static double _parseFee(dynamic rawFee) {
    if (rawFee == null) return 0;
    if (rawFee is int) return rawFee.toDouble();
    if (rawFee is double) return rawFee;
    if (rawFee is String) return double.tryParse(rawFee) ?? 0;
    return 0;
  }

  factory Instructor.fromJson(Map<String, dynamic> json) {
    // Normalize id
    String idStr;
    if (json['id'] is int) {
      idStr = json['id'].toString();
    } else if (json['id'] is String) {
      idStr = json['id'];
    } else {
      idStr = '';
    }
    // Normalize assignedSalonIds
    List<int> assignedSalonIds = [];
    if (json['assignedSalonIds'] is List) {
      assignedSalonIds = (json['assignedSalonIds'] as List)
          .map((e) => e is int ? e : int.tryParse(e.toString()) ?? 0)
          .toList();
    }
    // Normalize permissions
    List<String> permissions = [];
    final rawPermissions = json['permissions'];
    print(
      '[Instructor.fromJson] raw permissions: '
      '${rawPermissions.runtimeType} $rawPermissions',
    );
    if (rawPermissions is List) {
      permissions = rawPermissions.map((e) => e.toString()).toList();
    } else if (rawPermissions is String && rawPermissions.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawPermissions);
        if (decoded is List) {
          permissions = decoded.map((e) => e.toString()).toList();
        }
      } catch (e) {
        // Not a JSON string, treat as single permission
        permissions = [rawPermissions];
      }
    }
    print('[Instructor.fromJson] parsed permissions: $permissions');

    final groupSessionFee = _parseFee(json['groupSessionFee']);
    final individualSessionFee = _parseFee(json['individualSessionFee']);

    return Instructor(
      id: idStr,
      username: json['username'] ?? '',
      password: json['password'] ?? '',
      assignedSalonIds: assignedSalonIds,
      permissions: permissions,
      groupSessionFee: groupSessionFee,
      individualSessionFee: individualSessionFee,
      role: (json['role'] ?? 'instructor').toString(),
      isStudioOwner: _parseOwnerFlag(json),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'username': username,
      'password': password,
      'role': role,
      'assignedSalonIds': assignedSalonIds,
      'permissions': permissions,
      'groupSessionFee': groupSessionFee,
      'individualSessionFee': individualSessionFee,
    };
  }
}
