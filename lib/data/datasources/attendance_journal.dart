import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:intl/intl.dart';

import '../../domain/entities/schedule_entry.dart';
import 'attendance_parser.dart';

String _key(String name) =>
    name.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

String semesterFor(DateTime date) {
  final year = date.month >= 10 ? date.year : date.year - 1;
  // The timetable has dates but no semester codes. Winter exams end in February.
  final summer =
      date.month < 10 && (date.month > 2 || date.month == 2 && date.day >= 22);
  return '$year/${year + 1}${summer ? 'L' : 'Z'}';
}

typedef AttendanceCourse = ({String? semester, String name});
typedef AttendanceItem = ({
  String id,
  AttendanceRecord record,
  bool manual,
  bool hidden,
  bool? correction
});

extension AttendanceItemStatus on AttendanceItem {
  bool get present => correction ?? record.isRegistered;
  bool get absent => correction == null ? record.isAbsent : !correction!;
}

// Exam rows can use an unrelated course name or just an abbreviation.
final _exam = RegExp(
    r'(?:^|[^a-ząćęłńóśźż0-9])(?:egz(?:amin(?:y|acyjny|acyjna|acyjne)?)?|exam(?:ination)?|zer[oó]wka|termin poprawkowy)(?![a-ząćęłńóśźż0-9])');

bool _skipLesson(ScheduleEntry e) {
  final type = _key(e.classType);
  return e.isReservation ||
      e.groupId == 'user' ||
      e.subject.trim().isEmpty ||
      type == 'e' ||
      _exam.hasMatch(type) ||
      _exam.hasMatch(_key(e.subject)) ||
      type.contains('odwołan') ||
      type.contains('odwolan');
}

String _lessonId(AttendanceCourse course, String type, String stamp) =>
    jsonEncode([course.semester, _key(course.name), _key(type), stamp]);

typedef AttendanceSlot = ({String id, DateTime time, String end, String type});

DateTime? _start(DateTime day, String text) {
  final match = RegExp(r'^([01]?\d|2[0-3]):([0-5]\d)$').firstMatch(text.trim());
  if (match == null || day.year < 2000) return null;
  return DateTime(
      day.year, day.month, day.day, int.parse(match[1]!), int.parse(match[2]!));
}

class CourseAttendance {
  CourseAttendance(this.course);
  final AttendanceCourse course;
  bool matches(AttendanceCourse other) =>
      course.semester == other.semester &&
      _key(course.name) == _key(other.name);
  final lessons = <ScheduleEntry>[];
  final items = <AttendanceItem>[];
  final pending = <AttendanceSlot>[];
  final cancelled = <AttendanceSlot>[];
  final slots = <AttendanceSlot>[];

  void _prepareSlots(DateTime now, Set<String> excluded, bool portalLoaded) {
    final filled = {
      for (final item in items)
        if (item.manual) item.id
    };
    final needsEntries = portalLoaded && items.every((item) => item.manual);
    final byId = <String, AttendanceSlot>{};
    final moved = <DateTime, ScheduleEntry>{};
    final regular = <DateTime>{};

    void include(DateTime time, String type, String end) {
      final stamp = DateFormat('dd.MM.yyyy HH:mm').format(time);
      final id = _lessonId(course, type, stamp);
      byId[id] = (id: id, time: time, type: type, end: end);
    }

    for (final lesson in lessons) {
      if (lesson.isMoved) {
        final time =
            _start(lesson.newDate ?? lesson.date, lesson.newStartTime ?? '');
        if (time != null && !time.isAfter(now)) moved[time] = lesson;
        continue;
      }
      final start = _start(lesson.date, lesson.startTime);
      if (start == null || start.isAfter(now)) continue;
      regular.add(start);
      final type = lesson.classType.trim();
      include(start, type.isEmpty ? 'Inne zajęcia' : type, lesson.endTime);
    }
    // A move annotation and a full row can refer to the same meeting.
    for (final entry in moved.entries) {
      if (!regular.contains(entry.key)) {
        include(
            entry.key, 'Zajęcia przeniesione', entry.value.newEndTime ?? '');
      }
    }
    final sorted = byId.values.toList()
      ..sort((a, b) => b.time.compareTo(a.time));
    for (final slot in sorted) {
      if (excluded.contains(slot.id)) {
        cancelled.add(slot);
      } else {
        slots.add(slot);
        if (needsEntries && !filled.contains(slot.id)) pending.add(slot);
      }
    }
  }

  List<AttendanceItem> get visible => items.where((i) => !i.hidden).toList();
  String get counts {
    final active = visible;
    return 'Obecności: ${active.where((i) => i.present).length}  ·  Nieobecności: ${active.where((i) => i.absent).length}';
  }
}

class AttendanceJournal {
  const AttendanceJournal(
      {this.manual = const {},
      this.changes = const {},
      this.cancelled = const {}});
  final Set<String> cancelled;
  final Map<String, AttendanceRecord> manual;
  // null means excluded from the local summary, a bool overrides UEK's status.
  final Map<String, bool?> changes;

  static String storageKey(String username) =>
      'attendance_v1_${sha256.convert(utf8.encode(username.trim().toLowerCase()))}';

  String encode() => jsonEncode({
        'changes': changes,
        'cancelled': cancelled.toList(),
        'manual': {
          for (final e in manual.entries)
            e.key: {
              'name': e.value.subjectName,
              'semester': e.value.semesterCode,
              'type': e.value.classType,
              'time': e.value.openedAt,
              'present': e.value.isRegistered,
            }
        }
      });

  factory AttendanceJournal.decode(String? raw) {
    if (raw == null) return const AttendanceJournal();
    final data = jsonDecode(raw) as Map<String, dynamic>;
    final rows = data['manual'] as Map<String, dynamic>;
    return AttendanceJournal(
        changes: Map<String, bool?>.from(data['changes'] as Map),
        cancelled: Set<String>.from(data['cancelled'] as List? ?? const []),
        manual: {
          for (final e in rows.entries)
            e.key: _record((
              name: e.value['name'] as String,
              semester: e.value['semester'] as String?
            ), e.value['type'] as String, e.value['time'] as String,
                e.value['present'] as bool)
        });
  }

  static AttendanceRecord _record(
          AttendanceCourse course, String type, String time, bool present) =>
      AttendanceRecord(
          subjectName: course.name,
          semesterCode: course.semester,
          classType: type,
          classDetails: type,
          openedAt: time,
          registeredAt: '',
          status: present ? 'Obecność' : 'Nieobecność');

  AttendanceJournal add(
      AttendanceCourse course, String type, DateTime time, bool present) {
    final stamp = DateFormat('dd.MM.yyyy HH:mm').format(time);
    final id = _lessonId(course, type, stamp);
    return AttendanceJournal(
        manual: {...manual, id: _record(course, type, stamp, present)},
        changes: changes,
        cancelled: cancelled.difference({id}));
  }

  AttendanceJournal cancelLesson(String id) => AttendanceJournal(
      manual: {...manual}..remove(id),
      changes: changes,
      cancelled: {...cancelled, id});

  AttendanceJournal restoreLesson(String id) => AttendanceJournal(
      manual: manual, changes: changes, cancelled: cancelled.difference({id}));

  AttendanceJournal change(AttendanceItem item, bool? present) {
    if (item.manual) {
      final rows = {...manual};
      final old = item.record;
      if (present == null) {
        rows.remove(item.id);
      } else {
        rows[item.id] = _record(
            (name: old.subjectName, semester: old.semesterCode),
            old.classType,
            old.openedAt,
            present);
      }
      return AttendanceJournal(
          manual: rows, changes: changes, cancelled: cancelled);
    }
    return AttendanceJournal(
        manual: manual,
        cancelled: cancelled,
        changes: {...changes, item.id: present});
  }

  AttendanceJournal restore(String id) => AttendanceJournal(
      manual: manual, cancelled: cancelled, changes: {...changes}..remove(id));

  List<CourseAttendance> merge(
      AttendanceSnapshot? portal, Iterable<ScheduleEntry> plan,
      {DateTime? now}) {
    final courses = <(String?, String), CourseAttendance>{};
    CourseAttendance find(String? code, String name) => courses.putIfAbsent(
        (code, _key(name)),
        () => CourseAttendance((semester: code, name: name.trim())));
    final repeats = <String, int>{};
    for (final semester in portal?.semesters ?? const <AttendanceSemester>[]) {
      for (final subject in semester.subjects) {
        final course = find(semester.code, subject.name);
        for (final row in subject.records) {
          final key = jsonEncode([
            semester.code,
            _key(subject.name),
            _key(row.classDetails),
            row.openedAt
          ]);
          final index = repeats.update(key, (n) => n + 1, ifAbsent: () => 0);
          final id = '${sha256.convert(utf8.encode(key))}-$index';
          course.items.add((
            id: id,
            record: row,
            manual: false,
            hidden: changes.containsKey(id) && changes[id] == null,
            correction: changes[id]
          ));
        }
      }
    }
    final current = now ?? DateTime.now();
    final currentSemester = semesterFor(current);
    for (final e in plan) {
      if (_skipLesson(e)) continue;
      // The course belongs to the original timetable. A move note only
      // changes the meeting time, even in previously cached timetables.
      final date = e.originalDate ?? e.date;
      final semester = semesterFor(date);
      if (date.isAfter(current) && semester != currentSemester) continue;
      find(semester, e.subject).lessons.add(e);
    }
    // Prepend oldest first so each class type shows its newest meeting first.
    final format = DateFormat('dd.MM.yyyy HH:mm');
    final ordered = [
      for (final e in manual.entries)
        (
          entry: e,
          time:
              format.tryParseStrict(e.value.openedAt)?.millisecondsSinceEpoch ??
                  0
        ),
    ]..sort((a, b) {
        final byTime = a.time.compareTo(b.time);
        return byTime != 0 ? byTime : a.entry.key.compareTo(b.entry.key);
      });
    for (final dated in ordered) {
      final e = dated.entry;
      final row = e.value;
      find(row.semesterCode, row.subjectName).items.insert(0, (
        id: e.key,
        record: row,
        manual: true,
        hidden: false,
        correction: null
      ));
    }
    // UEK sometimes lists several course names in one exam row without
    // marking the type as an exam. Do not turn it into another course or
    // append the exam to the regular course's attendance slots.
    final standalone =
        courses.keys.where((key) => !key.$2.contains(',')).toSet();
    courses.removeWhere((key, course) {
      if (course.items.isNotEmpty || !key.$2.contains(',')) return false;
      final names =
          key.$2.split(',').map(_key).where((n) => n.isNotEmpty).toSet();
      if (names.length < 3 ||
          !names.any((name) => standalone.contains((key.$1, name)))) {
        return false;
      }
      // Allow for a resit, but keep recurring classes with commas in the name.
      return course.lessons.map((lesson) => lesson.date).toSet().length <= 2;
    });
    for (final course in courses.values) {
      course._prepareSlots(current, cancelled, portal != null);
    }
    int order(String? code) => code == null
        ? 0
        : int.parse(code.substring(0, 4)) * 2 + (code.endsWith('L') ? 1 : 0);
    return courses.values.toList()
      ..sort((a, b) {
        final cmp =
            order(b.course.semester).compareTo(order(a.course.semester));
        return cmp == 0
            ? _key(a.course.name).compareTo(_key(b.course.name))
            : cmp;
      });
  }
}
