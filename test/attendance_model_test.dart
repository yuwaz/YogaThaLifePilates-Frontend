import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/attendance.dart';
import 'package:frontend/models/member_self_models.dart';

void main() {
  group('Attendance.fromJson instructor parsing', () {
    Map<String, dynamic> baseJson() => {
      'id': 1,
      'memberId': 10,
      'salonId': 5,
      'equipmentId': null,
      'date': '2026-10-29T10:30:00.000',
      'deleted': false,
    };

    test('parses instructorId as int', () {
      final attendance = Attendance.fromJson({
        ...baseJson(),
        'instructorId': 7,
      });
      expect(attendance.instructorId, 7);
      expect(attendance.instructorName, isNull);
    });

    test('parses instructorId from string', () {
      final attendance = Attendance.fromJson({
        ...baseJson(),
        'instructorId': '7',
      });
      expect(attendance.instructorId, 7);
    });

    test('parses Instructor map with username (staff contract)', () {
      final attendance = Attendance.fromJson({
        ...baseJson(),
        'instructorId': 7,
        'Instructor': {'id': 7, 'username': 'ayse'},
      });
      expect(attendance.instructorId, 7);
      expect(attendance.instructorName, 'ayse');
    });

    test('parses lowercase instructor map with name (member-self shape)', () {
      final attendance = Attendance.fromJson({
        ...baseJson(),
        'instructor': {'id': 3, 'name': 'Mehmet'},
      });
      expect(attendance.instructorId, 3);
      expect(attendance.instructorName, 'Mehmet');
    });

    test('legacy attendance without instructor parses safely', () {
      final attendance = Attendance.fromJson(baseJson());
      expect(attendance.instructorId, isNull);
      expect(attendance.instructorName, isNull);
      expect(attendance.kind, 'completed');
      expect(attendance.isNoShow, isFalse);
    });

    test('parses no-show kind and its studio-local date', () {
      final attendance = Attendance.fromJson({
        ...baseJson(),
        'kind': 'no_show',
        'noShowLocalDate': '2026-10-30',
      });
      expect(attendance.isNoShow, isTrue);
      expect(attendance.displayDate, DateTime(2026, 10, 30));
      expect(attendance.toJson()['kind'], 'no_show');
    });

    test('null Instructor map parses safely', () {
      final attendance = Attendance.fromJson({
        ...baseJson(),
        'instructorId': null,
        'Instructor': null,
      });
      expect(attendance.instructorId, isNull);
      expect(attendance.instructorName, isNull);
    });

    test('toJson round-trips instructorId', () {
      final attendance = Attendance(
        id: 1,
        memberId: 10,
        salonId: 5,
        date: DateTime(2026, 10, 29, 10, 30),
        instructorId: 7,
        instructorName: 'ayse',
      );
      final json = attendance.toJson();
      expect(json['instructorId'], 7);
      expect(json['instructorName'], 'ayse');
    });
  });

  test('member history defaults legacy records to completed', () {
    final legacy = MemberAttendance.fromJson({'id': 1});
    final noShow = MemberAttendance.fromJson({'id': 2, 'kind': 'no_show'});
    expect(legacy.kind, 'completed');
    expect(legacy.isNoShow, isFalse);
    expect(noShow.isNoShow, isTrue);
  });
}
