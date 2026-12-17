import 'dart:convert';

import '../models/instructor.dart';
import '../models/member.dart';
import '../providers/auth_provider.dart';

export '../providers/auth_provider.dart'
    show parseStaffPermissions, parseAssignedSalonIds, parseStudioOwnerFlag;

const String kStaffRoleAdmin = 'admin';
const String kStaffRoleInstructor = 'instructor';

/// Reads the staff user id from the JWT `id` claim; null when unavailable.
int? readStaffUserIdFromToken(String? token) {
  final normalized = (token ?? '').trim();
  if (normalized.isEmpty) return null;
  final parts = normalized.split('.');
  if (parts.length != 3) return null;
  try {
    final payload = utf8.decode(
      base64Url.decode(base64Url.normalize(parts[1])),
    );
    final decoded = jsonDecode(payload);
    if (decoded is! Map) return null;
    return _readPositiveInt(decoded['id']);
  } catch (_) {
    return null;
  }
}

/// Resolves the studio owner's user id from the staff list.
///
/// Only an explicit `isStudioOwner: true` on a staff-list entry identifies the
/// owner; a missing or false flag never does. Returns null when no entry is
/// flagged.
int? resolveStudioOwnerUserId(Iterable<Instructor> staff) {
  for (final user in staff) {
    if (user.isStudioOwner != true) continue;
    final id = int.tryParse(user.id);
    if (id != null && id > 0) return id;
  }
  return null;
}

bool isStaffAdminRole(String? role) => (role ?? '').trim() == kStaffRoleAdmin;

bool _hasPagePermission(AuthState auth, String key) =>
    isStaffAdminRole(auth.role) || auth.permissions.contains(key);

/// Attendance creation requires the `attendances` page permission.
bool canRecordAttendance(AuthState auth) =>
    _hasPagePermission(auth, 'attendances');

/// Payment creation requires the `payments` page permission (edit/delete
/// stay admin-only, see [StaffAccess.canManagePaymentRecords]).
bool canRecordPayment(AuthState auth) => _hasPagePermission(auth, 'payments');

/// Mirrors MembersPage access: the `members` page permission, and for
/// instructors the member must share one of their assigned salons.
bool canOpenMemberDetail(AuthState auth, Member member) {
  if (!_hasPagePermission(auth, 'members')) return false;
  if (isStaffAdminRole(auth.role)) return true;
  return member.assignedSalonIds.any(auth.assignedSalonIds.contains);
}

/// Derived access context for the signed-in staff user.
class StaffAccess {
  final bool isAdmin;
  final int? currentUserId;
  final int? ownerUserId;

  /// Owner status asserted by `/auth/me` for the signed-in user.
  final bool sessionIsStudioOwner;

  const StaffAccess({
    required this.isAdmin,
    required this.currentUserId,
    required this.ownerUserId,
    this.sessionIsStudioOwner = false,
  });

  factory StaffAccess.resolve(AuthState auth, Iterable<Instructor> staff) {
    return StaffAccess(
      isAdmin: isStaffAdminRole(auth.role),
      currentUserId: readStaffUserIdFromToken(auth.token),
      ownerUserId: resolveStudioOwnerUserId(staff),
      sessionIsStudioOwner: auth.isStudioOwner,
    );
  }

  /// Owner only when the backend says so, either on the session profile or
  /// on this user's own staff-list entry; the admin role alone is never enough.
  bool get isOwner =>
      isAdmin &&
      (sessionIsStudioOwner ||
          (currentUserId != null &&
              ownerUserId != null &&
              currentUserId == ownerUserId));

  /// Only the owner may grant or revoke the admin role (backend returns
  /// 403 STUDIO_OWNER_REQUIRED otherwise).
  bool get canToggleAdminRole => isOwner;

  /// Payment/expense edit & delete require the admin role (owner or staff
  /// admin); ordinary instructors never get them regardless of permissions.
  bool get canManagePaymentRecords => isAdmin;

  bool isOwnerAccount(Instructor target) {
    if (target.isStudioOwner == true) return true;
    final targetId = int.tryParse(target.id);
    if (ownerUserId != null && targetId == ownerUserId) return true;
    // The signed-in owner's own row, when the list omits the flag.
    return sessionIsStudioOwner && isSelf(target);
  }

  bool isSelf(Instructor target) =>
      currentUserId != null && int.tryParse(target.id) == currentUserId;

  /// Whether the staff edit form may be opened for [target].
  bool canEditStaff(Instructor target) {
    if (isOwnerAccount(target)) return false;
    if (isStaffAdminRole(target.role)) return isAdmin;
    return true;
  }

  bool canResetStaffPassword(Instructor target) => canEditStaff(target);

  /// Only the owner may delete admin accounts; the owner account itself is
  /// never deletable.
  bool canDeleteStaff(Instructor target) {
    if (isOwnerAccount(target)) return false;
    if (isStaffAdminRole(target.role)) return isOwner;
    return true;
  }

  /// Fee-only edit for the owner account (visible only to the owner).
  bool canEditOwnerFees(Instructor target) => isOwnerAccount(target) && isOwner;
}

/// Builds the JSON body for `POST/PUT /settings/users`.
///
/// [includeRole] must be false when the actor is not allowed to change the
/// role, so the backend keeps the stored role untouched.
Map<String, dynamic> buildStaffUserPayload(
  Instructor instructor, {
  required bool isCreate,
  required bool includeRole,
}) {
  final body = <String, dynamic>{
    'username': instructor.username,
    'assignedSalonIds': instructor.assignedSalonIds,
    'permissions': instructor.permissions,
    'groupSessionFee': instructor.groupSessionFee,
    'individualSessionFee': instructor.individualSessionFee,
  };
  if (isCreate) {
    body['password'] = instructor.password;
    body['role'] = instructor.role;
  } else if (includeRole) {
    body['role'] = instructor.role;
  }
  return body;
}

int? _readPositiveInt(dynamic value) {
  if (value is int) return value > 0 ? value : null;
  if (value is num) {
    final parsed = value.toInt();
    return parsed > 0 ? parsed : null;
  }
  if (value is String) {
    final parsed = int.tryParse(value.trim());
    return parsed != null && parsed > 0 ? parsed : null;
  }
  return null;
}
