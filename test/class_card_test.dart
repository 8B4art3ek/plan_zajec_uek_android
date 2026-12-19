import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_zajec_uek/core/theme/app_theme.dart';
import 'package:plan_zajec_uek/domain/entities/schedule_entry.dart';
import 'package:plan_zajec_uek/presentation/widgets/class_card.dart';
import 'package:plan_zajec_uek/presentation/widgets/schedule_entry_details_sheet.dart';

ScheduleEntry _entry(String id, String start, String end,
        {bool moved = false}) =>
    ScheduleEntry(
      id: id,
      subject: 'Instrumentarium przetwarzania danych',
      classType: 'Ćwiczenia e-learningowe',
      lecturer: 'Prowadzący z długim nazwiskiem',
      room: 'Biblioteka, sala 425',
      date: DateTime(2026, 10, 17),
      startTime: start,
      endTime: end,
      weekday: 'sobota',
      durationHours: 2,
      groupId: '1',
      groupType: GroupType.dean,
      isMoved: moved,
      newDate: moved ? DateTime(2026, 11, 20) : null,
      newStartTime: moved ? '16:45' : null,
      newEndTime: moved ? '18:15' : null,
    );

void main() {
  testWidgets('same-day move shows new hours and the original UEK note on tap',
      (tester) async {
    const note = 'zmiana godziny na 15:00-16:30';
    final old = _entry('1', '08:00', '09:30');
    final entry = old.copyWith(
      isMoved: true,
      newDate: old.date,
      newStartTime: '15:00',
      newEndTime: '16:30',
      moveNote: note,
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
            builder: (context) => ClassCard(
                  entry: entry,
                  onTap: () => showScheduleEntryDetailsSheet(
                      context: context, entry: entry),
                )),
      ),
    ));
    expect(tester.widget<Text>(find.text('08:00 - 09:30')).style?.decoration,
        TextDecoration.lineThrough);
    expect(find.text('Nowa godzina: 15:00-16:30'), findsOneWidget);
    await tester.tap(find.byType(ClassCard));
    await tester.pumpAndSettle();
    expect(find.text('Pierwotny termin'), findsOneWidget);
    expect(find.text('17.10.2026 15:00 - 16:30'), findsOneWidget);
    expect(find.text(note), findsOneWidget);
  });

  testWidgets('compact card keeps the entire new time on one line',
      (tester) async {
    final old = _entry('1', '08:00', '09:30');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 148,
          child: ClassCard(
            compact: true,
            margin: EdgeInsets.zero,
            entry: old.copyWith(
              isMoved: true,
              newDate: old.date,
              newStartTime: '15:00',
              newEndTime: '16:30',
            ),
          ),
        ),
      ),
    ));
    final label = find.text('Nowa godzina: 15:00-16:30');
    expect(tester.widget<Text>(label).maxLines, 1);
    expect(
        tester
            .getRect(find.byType(ClassCard))
            .contains(tester.getBottomRight(label)),
        isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows the UEK note when the target is unknown', (tester) async {
    const note = 'Termin do ustalenia';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ClassCard(
          entry: _entry('1', '08:00', '09:30')
              .copyWith(isMoved: true, moveNote: note),
        ),
      ),
    ));
    expect(find.text(note), findsOneWidget);
  });

  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets('full and half cards fit at text scale $scale', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        theme: AppTheme.themeFor(AppThemeKind.midnight),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: Scaffold(
              body: ListView(
                  children: buildScheduleWidgets([
            _entry('1', '09:00', '10:30'),
            _entry('2', '10:45', '12:15'),
            _entry('3', '10:45', '12:15', moved: true),
          ]))),
        ),
      ));
      expect(tester.takeException(), isNull);
      final cards = find.byType(ClassCard);
      expect(cards, findsNWidgets(3));
      expect(tester.getSize(cards.at(1)).height,
          tester.getSize(cards.at(2)).height);
    });
  }

  test('break starts at the last actual class, ignoring moved entries', () {
    final widgets = buildScheduleWidgets([
      _entry('1', '08:00', '09:30'),
      _entry('2', '09:45', '11:15', moved: true),
      _entry('3', '15:00', '16:30'),
    ]);
    expect(widgets.whereType<BreakBlock>().single.minutes, 330);
  });

  test('overlapping long class prevents a false break', () {
    final widgets = buildScheduleWidgets([
      _entry('1', '09:00', '13:00'),
      _entry('2', '10:00', '11:00'),
      _entry('3', '12:00', '13:00'),
    ]);
    expect(widgets.whereType<BreakBlock>(), isEmpty);
  });

  test('does not show fifteen-minute breaks', () {
    final widgets = buildScheduleWidgets([
      _entry('1', '09:00', '10:30'),
      _entry('2', '10:45', '12:15'),
    ]);
    expect(widgets.whereType<BreakBlock>(), isEmpty);
  });
}
