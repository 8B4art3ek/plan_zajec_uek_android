import 'package:flutter_test/flutter_test.dart';
import 'package:plan_zajec_uek/data/datasources/attendance_journal.dart';
import 'package:plan_zajec_uek/data/datasources/attendance_parser.dart';
import 'package:plan_zajec_uek/domain/entities/schedule_entry.dart';

const empty = AttendanceSnapshot(
    pageTitle: '', requiresLogin: false, headers: [], rows: [], isEmpty: true);
const journal = AttendanceJournal();
final now = DateTime(2026, 12, 19, 12);
final lesson = ScheduleEntry(
    id: '1',
    subject: 'Metody numeryczne',
    classType: 'CW',
    date: DateTime(2026, 12, 15),
    startTime: '8:00',
    endTime: '09:30',
    lecturer: '',
    room: '',
    weekday: '',
    durationHours: 2,
    groupId: 'g1',
    groupType: GroupType.dean);

void main() {
  test(
      'manual entries follow meeting time across years, after reload and edits',
      () {
    const course = (name: 'Metody numeryczne', semester: '2026/2027Z');
    final added = journal
        .add(course, 'CW', DateTime(2027, 1, 4, 15), true)
        .add(course, 'CW', DateTime(2026, 12, 31, 12), false)
        .add(course, 'CW', DateTime(2027, 1, 4, 8), false)
        .add(course, 'CW', DateTime(2026, 11, 30, 11), true);
    final saved = AttendanceJournal.decode(added.encode());
    final items = saved.merge(empty, []).single.visible;
    final edited = saved.change(items.last, false);
    for (final rows in [items, edited.merge(empty, []).single.visible]) {
      expect(rows.map((item) => item.record.openedAt), [
        '04.01.2027 15:00',
        '04.01.2027 08:00',
        '31.12.2026 12:00',
        '30.11.2026 11:00',
      ]);
    }
  });

  const examTitle = 'Mathematics, Metody numeryczne, Numerical Methods';
  final exam = lesson.copyWith(
      date: DateTime(2027, 1, 25), subject: examTitle, classType: '');

  test('a combined exam title adds neither a subject nor a nineteenth slot',
      () {
    final plan = [
      exam,
      for (var day = 1; day <= 18; day++)
        lesson.copyWith(date: DateTime(2026, 12, day)),
      exam.copyWith(date: DateTime(2027, 2, 8), classType: 'Inne'),
    ];
    for (final date in [now, DateTime(2027, 2, 10)]) {
      final course = journal.merge(empty, plan, now: date).single;
      expect(course.course.name, lesson.subject);
      expect(course.pending, hasLength(18));
    }
  });

  test(
      'combined title detection respects semester, full names and real entries',
      () {
    final otherSemester = lesson.copyWith(date: DateTime(2025, 12, 15));
    final unrelated = lesson.copyWith(subject: 'Metody numeryczne II');
    final recurring = [
      exam,
      for (final day in [20, 21]) exam.copyWith(date: DateTime(2027, 1, day))
    ];
    expect(journal.merge(empty, [exam, otherSemester], now: now), hasLength(2));
    expect(journal.merge(empty, [exam, unrelated], now: now), hasLength(2));
    expect(
        journal.merge(empty, [...recurring, lesson], now: now), hasLength(2));
    final edited =
        journal.add((name: examTitle, semester: '2026/2027Z'), 'CW', now, true);
    expect(
        edited
            .merge(empty, [exam, lesson], now: now)
            .first
            .visible
            .single
            .present,
        isTrue);
    const portal =
        AttendanceSnapshot(pageTitle: '', requiresLogin: false, headers: [
      'Identyfikator',
      'Status'
    ], rows: [
      ['$examTitle, CW, grupa 1\n26/27Z', 'Zarejestrowano']
    ]);
    expect(
        journal
            .merge(portal, [exam, lesson], now: now)
            .first
            .visible
            .single
            .present,
        isTrue);
  });

  test('cached moves and future plan rows do not create phantom semesters', () {
    final courses = journal.merge(
        empty,
        [
          lesson.copyWith(
              subject: 'E-biznes',
              isMoved: true,
              newDate: DateTime(2062, 12, 16),
              newStartTime: '10:00'),
          lesson.copyWith(
              isMoved: true,
              newDate: DateTime(2027, 12, 8),
              newStartTime: '09:00'),
          lesson.copyWith(date: DateTime(2062, 12, 16), subject: 'E-biznes'),
          lesson.copyWith(
              date: DateTime(2027, 12, 8),
              subject: 'Wprowadzenie do baz danych'),
          lesson.copyWith(date: DateTime(2027, 1, 7), subject: 'Statystyka'),
          lesson.copyWith(date: DateTime(2025, 12, 17)),
        ],
        now: now);
    expect(courses.map((c) => c.course.semester).toSet(),
        {'2026/2027Z', '2025/2026Z'});
    expect(
        courses
            .where((c) => c.course.semester == '2026/2027Z')
            .map((c) => c.course.name),
        ['E-biznes', 'Metody numeryczne', 'Statystyka']);
    expect(courses.expand((c) => c.pending).single.time,
        DateTime(2025, 12, 17, 8));
  });

  test(
      'exam aliases, cancelled and invalid slots do not become attendance tasks',
      () {
    final courses = journal.merge(
        empty,
        [
          for (final type in [
            'Egzamin',
            'EGZ. poprawkowy',
            'Egzamin ustny',
            'E',
            'Zerówka',
            'odwołane zajęcia'
          ])
            lesson.copyWith(subject: 'MN', classType: type),
          for (final subject in [
            'Egzamin z MN',
            'Metody num. – EGZ',
            'Exam: numerical methods',
            'MN (termin poprawkowy)'
          ])
            lesson.copyWith(subject: subject),
          lesson.copyWith(startTime: '24:01'),
          lesson.copyWith(isMoved: true),
          lesson.copyWith(date: DateTime(2026, 12, 19), startTime: '12:01'),
          lesson,
          lesson.copyWith(startTime: '08:00', groupId: 'g2'),
          lesson.copyWith(startTime: '09:45', endTime: '11:15'),
        ],
        now: now);
    expect(courses.single.course.name, lesson.subject);
    expect(courses.single.pending.map((e) => e.time),
        [DateTime(2026, 12, 15, 9, 45), DateTime(2026, 12, 15, 8)]);
    expect(courses.single.visible, isEmpty);
  });

  test(
      'a moved meeting uses only the new slot and prefers its full timetable row',
      () {
    final moved = lesson.copyWith(
        isMoved: true,
        classType: 'Przeniesienie zajęć',
        newDate: DateTime(2026, 12, 17),
        newStartTime: '15:00',
        newEndTime: '16:30');
    final expected = DateTime(2026, 12, 17, 15);
    expect(journal.merge(empty, [moved], now: now).single.pending.single.time,
        expected);
    final full = lesson.copyWith(
        date: DateTime(2026, 12, 17), startTime: '15:00', endTime: '16:30');
    final slot =
        journal.merge(empty, [moved, full], now: now).single.pending.single;
    expect(slot.type, 'CW');
    expect(slot.time, expected);
  });

  test('saved decisions survive rebuilds and leave unrelated meetings pending',
      () {
    final plan = [
      lesson,
      lesson.copyWith(date: DateTime(2026, 12, 16)),
      lesson.copyWith(date: DateTime(2026, 12, 17))
    ];
    final course = journal.merge(empty, plan, now: now).single;
    final slots = course.pending;
    final updated = AttendanceJournal.decode('{"manual":{},"changes":{}}')
        .add(course.course, slots.first.type, slots.first.time, true)
        .cancelLesson(slots[1].id);
    final restored = AttendanceJournal.decode(updated.encode());
    final view = restored.merge(empty, plan.reversed, now: now).single;
    expect(view.pending.single, slots.last);
    expect(view.cancelled.single, slots[1]);
    expect(view.visible.single.present, isTrue);
    final manual =
        restored.add(course.course, slots[1].type, slots[1].time, false);
    expect(manual.cancelled, isEmpty);
    expect(
        manual.merge(empty, plan, now: now).single.pending.single, slots.last);
  });

  test('a missing portal response or a real register is not an empty register',
      () {
    const snapshot =
        AttendanceSnapshot(pageTitle: '', requiresLogin: false, headers: [
      'Identyfikator',
      'Status'
    ], rows: [
      ['Metody numeryczne, CW, grupa 4\n26/27Z', 'Brak obecności']
    ]);
    expect(journal.merge(null, [lesson], now: now).single.pending, isEmpty);
    final courses = journal.merge(
        snapshot, [lesson, lesson.copyWith(date: DateTime(2025, 12, 1))],
        now: now);
    expect(courses.first.pending, isEmpty);
    expect(courses.first.visible.single.absent, isTrue);
    expect(courses.last.pending, hasLength(1));
  });
}
