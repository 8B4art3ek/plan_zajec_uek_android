import 'package:flutter_test/flutter_test.dart';
import 'package:plan_zajec_uek/data/datasources/schedule_parser.dart';
import 'package:plan_zajec_uek/domain/entities/schedule_entry.dart';

List<ScheduleEntry> parseMoved(String note) => ScheduleParser().parse('''
  <table class="zajecia">
    <tr>
      <td rowspan="2">2026-12-15</td><td rowspan="2">Wt 08:00 - 09:30 (2g.)</td>
      <td>Metody numeryczne</td><td>Przeniesienie zajęć</td><td>Jan</td><td></td>
    </tr>
    <tr><td colspan="4"><i>$note</i></td></tr>
    <tr>
      <td>2026-12-16</td><td>Śr 11:00 - 12:30 (2g.)</td>
      <td>Metody numeryczne</td><td>Wykład</td><td>Jan</td><td>A</td>
    </tr>
  </table>
''', '1', GroupType.dean);

void main() {
  test('UEK time-only move keeps the date and crosses out the old hours', () {
    final entries = parseMoved('zmiana godziny na 15:00-16:30');
    expect(entries, hasLength(2));
    final moved = entries.first;
    expect(moved.isMoved, isTrue);
    expect(moved.startTime, '08:00');
    expect(moved.endTime, '09:30');
    expect(moved.newDate, DateTime(2026, 12, 15));
    expect(moved.newStartTime, '15:00');
    expect(moved.newEndTime, '16:30');
    expect(moved.moveNote, 'zmiana godziny na 15:00-16:30');
    expect(entries.last.isMoved, isFalse);
  });

  test('handles nested formatting, non-breaking spaces and a long dash', () {
    final moved =
        parseMoved('Zmiana godziny na&nbsp;<b>9:15 – 10:45</b>').first;
    expect(moved.newDate, moved.date);
    expect(moved.newStartTime, '09:15');
    expect(moved.newEndTime, '10:45');
  });

  test('a single new start does not imply a new end', () {
    final moved = parseMoved('Przeniesiono na godz. 14:15').first;
    expect(moved.newDate, moved.date);
    expect(moved.newStartTime, '14:15');
    expect(moved.newEndTime, isNull);
  });

  test('a new day with hours takes precedence over the original day', () {
    final moved =
        parseMoved('Przeniesiono na 18.12.2026 godz. 11:15-12:45').first;
    expect(moved.newDate, DateTime(2026, 12, 18));
    expect(moved.newStartTime, '11:15');
    expect(moved.newEndTime, '12:45');
  });

  test('an unstructured annotation is kept without guessing the date', () {
    const note = 'Termin do ustalenia z prowadzącym';
    final moved = parseMoved(note).first;
    expect(moved.moveNote, note);
    expect(moved.newDate, isNull);
    expect(moved.newStartTime, isNull);
  });

  test('a dated move does not reuse the original time range', () {
    final entry = parseMoved('Przeniesione na 08.01').first;
    expect(entry.newDate, DateTime(2027, 1, 8));
    expect(entry.newStartTime, isNull);
    expect(entry.newEndTime, isNull);
  });

  test('an earlier meeting without a year stays in the same December', () {
    final moved = parseMoved('Przeniesiono na 08.12 godz. 09:00-10:30').first;
    expect(moved.newDate, DateTime(2026, 12, 8));
    expect(moved.newStartTime, '09:00');
  });

  test('a mistyped year stays a note and cannot create a meeting in 2062', () {
    const note = 'Przeniesiono na 18.12.2062 godz. 09:00-10:30';
    final moved = parseMoved(note).first;
    expect(moved.moveNote, note);
    expect(moved.newDate, isNull);
    expect(moved.newStartTime, isNull);
  });

  test('no annotation never borrows hours from the next class', () {
    final moved = parseMoved('').first;
    expect(moved.newDate, isNull);
    expect(moved.newStartTime, isNull);
  });
}
