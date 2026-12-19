import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_zajec_uek/data/datasources/auth_service.dart';
import 'package:plan_zajec_uek/data/datasources/attendance_journal.dart';
import 'package:plan_zajec_uek/data/datasources/attendance_parser.dart';
import 'package:plan_zajec_uek/data/datasources/local_database.dart';
import 'package:plan_zajec_uek/domain/entities/group.dart';
import 'package:plan_zajec_uek/domain/entities/schedule_entry.dart';
import 'package:plan_zajec_uek/domain/entities/subject_filter.dart';
import 'package:plan_zajec_uek/presentation/providers/providers.dart';
import 'package:plan_zajec_uek/presentation/screens/attendance/attendance_screen.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

const _subject = 'Instrumentarium przetwarzania danych';
final _result = {
  'title': 'Moje obecności',
  'isLogin': false,
  'headers': ['Identyfikator', 'Status'],
  'rows': [
    ['$_subject, CW, grupa 1', 'Zarejestrowano'],
  ],
};

class _TestAuthService extends AuthService {
  @override
  Future<Credentials?> getCredentials() async =>
      const Credentials(username: 'test', password: 'test');
}

class _TestWebViewPlatform extends WebViewPlatform {
  _TestWebViewPlatform(
      {this.simulateLogin = false, this.failFirstLoad = false, this.result});

  final bool simulateLogin;
  final bool failFirstLoad;
  final Map<String, Object?>? result;
  late _TestWebViewController controller;

  @override
  PlatformWebViewController createPlatformWebViewController(
    PlatformWebViewControllerCreationParams params,
  ) =>
      controller = _TestWebViewController(params)
        ..simulateLogin = simulateLogin
        ..failFirstLoad = failFirstLoad
        ..result = result ?? _result;

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
    PlatformWebViewWidgetCreationParams params,
  ) =>
      _TestWebViewWidget(params);
}

class _TestWebViewWidget extends PlatformWebViewWidget {
  _TestWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _TestWebViewController extends PlatformWebViewController {
  _TestWebViewController(super.params) : super.implementation();

  int loads = 0;
  String loadedUrl = '';
  int reads = 0;
  int logins = 0;
  bool failFirstLoad = false;
  bool simulateLogin = false;
  Map<String, Object?> result = _result;

  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}

  @override
  Future<void> setBackgroundColor(Color color) async {}

  @override
  Future<void> clearCache() async {}

  @override
  Future<void> loadRequest(LoadRequestParams params) async {
    loads++;
    loadedUrl = params.uri.toString();
    if (failFirstLoad && loads == 1) throw StateError('Network unavailable');
  }

  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async {
    if (javaScript.contains('HTMLFormElement.prototype.submit.call(form)')) {
      logins++;
      return true;
    }
    reads++;
    if (simulateLogin && reads < 5) {
      return jsonEncode({
        'title': 'Logowanie',
        'documentId': 'login-1',
        'isLogin': reads == 2 || reads == 3,
        'headers': [],
        'rows': [],
      });
    }
    return jsonEncode({...result, 'url': loadedUrl});
  }
}

class _Db extends Fake implements LocalDatabase {
  final values = <String, String>{};
  @override
  Future<String?> getSetting(String key) async => values[key];
  @override
  Future<void> setSetting(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<List<Group>> getAllGroups() async =>
      const [Group(groupId: '1', groupType: GroupType.dean)];
  @override
  Future<List<SubjectFilter>> getAllSubjectFilters() async =>
      const [SubjectFilter(subject: 'Ukryty', groupId: '1', isHidden: true)];
  @override
  Future<List<ScheduleEntry>> getSavedEntries() async {
    final entry = ScheduleEntry(
        id: 'e',
        subject: 'Metody numeryczne',
        classType: 'CW',
        lecturer: '',
        room: '',
        date: DateTime(2026, 10, 12),
        startTime: '08:00',
        endTime: '09:30',
        weekday: '',
        durationHours: 2,
        groupId: '1',
        groupType: GroupType.dean);
    return [
      entry,
      entry,
      entry.copyWith(subject: 'Ukryty'),
      entry.copyWith(subject: 'Inna grupa', groupId: '2'),
      entry.copyWith(subject: 'MN', classType: 'Egzamin pisemny'),
      entry.copyWith(subject: 'Metody num. (egz.)'),
      entry.copyWith(subject: 'Sala', classType: 'Rezerwacja')
    ];
  }
}

Widget _app(Widget home, [_Db? db]) => ProviderScope(
      overrides: [
        if (db != null) localDatabaseProvider.overrideWithValue(db),
        authServiceProvider.overrideWithValue(_TestAuthService())
      ],
      child: MaterialApp(home: home),
    );

void main() {
  test('local exclusions are scoped to account, group, session and semester',
      () {
    expect(AttendanceJournal.storageKey('a'),
        isNot(AttendanceJournal.storageKey('b')));
    AttendanceSnapshot snapshot(String status) =>
        AttendanceSnapshot(pageTitle: '', requiresLogin: false, headers: const [
          'Identyfikator',
          'Status',
          'Termin otwarcia'
        ], rows: [
          ['Matma, CW, grupa 1\n26/27Z', status, '14.12.2026 10:00'],
          [
            'Matma, CW, grupa 2\n26/27Z',
            'Nie zarejestrowano',
            '14.12.2026 10:00'
          ],
          ['Matma, CW, grupa 1\n26/27Z', 'Zarejestrowano', '15.12.2026 10:00'],
          ['Matma, CW, grupa 1\n25/26Z', 'Brak obecności', '14.12.2025 10:00'],
        ]);
    const journal = AttendanceJournal();
    final initial = journal.merge(snapshot('Brak obecności'), []);
    expect(initial, hasLength(2));
    final item = initial.first.items.first;
    final edited =
        AttendanceJournal.decode(journal.change(item, null).encode());
    final after = edited.merge(snapshot('Zarejestrowano'), []);
    expect(after.first.visible, hasLength(2));
    expect(after.first.visible.first.absent, isTrue);
    expect(after.last.visible, hasLength(1));
    expect(
        edited
            .restore(item.id)
            .merge(snapshot('Zarejestrowano'), [])
            .first
            .visible
            .first
            .present,
        isTrue);
  });

  testWidgets(
      'plan-only subject, manual absence, correction and removal persist',
      (tester) async {
    final db = _Db();
    WebViewPlatform.instance = _TestWebViewPlatform(
        result: {..._result, 'rows': <List<String>>[], 'isEmpty': true});
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(_app(AttendanceScreen(), db));
    await tester.pumpAndSettle();
    expect(find.text('Przedmioty: 1'), findsOneWidget);
    await tap(find.text('Metody numeryczne'));
    await tap(find.text('Dodaj wpis'));
    await tap(find.widgetWithText(ChoiceChip, 'Nieobecność'));
    await tap(find.text('Zapisz'));
    expect(find.text('Wpis ręczny'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(AttendanceScreen(), db));
    await tester.pumpAndSettle();
    expect(find.textContaining('Nieobecności: 1'), findsOneWidget);
    await tap(find.text('Metody numeryczne'));
    await tap(find.byTooltip('Opcje wpisu'));
    await tap(find.text('Oznacz obecność'));
    expect(find.textContaining('Obecności: 1'), findsOneWidget);
    await tap(find.byTooltip('Opcje wpisu'));
    await tap(find.text('Usuń wpis'));
    await tap(find.text('Usuń'));
    expect(find.text('Do uzupełnienia (1)'), findsOneWidget);
    expect(
        AttendanceJournal.decode(
                db.values[AttendanceJournal.storageKey('test')])
            .manual,
        isEmpty);
  });

  testWidgets('mark a planned lesson, cancel, restore and reclassify it',
      (tester) async {
    final db = _Db();
    WebViewPlatform.instance = _TestWebViewPlatform(
        result: {..._result, 'rows': <List<String>>[], 'isEmpty': true});
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_app(AttendanceScreen(), db));
    await tester.pumpAndSettle();
    expect(find.text('Przedmioty: 1'), findsOneWidget);
    expect(find.text('Do uzupełnienia: 1'), findsOneWidget);
    await tap(find.text('Metody numeryczne'));
    expect(find.text('12.10.2026  ·  08:00–09:30'), findsOneWidget);
    await tap(find.text('Zajęcia się nie odbyły'));
    expect(find.text('Do uzupełnienia (1)'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(AttendanceScreen(), db));
    await tester.pumpAndSettle();
    await tap(find.text('Metody numeryczne'));
    expect(find.textContaining('Obecności: 0  ·  Nieobecności: 0'),
        findsOneWidget);
    await tap(find.text('Nie odbyły się (1)'));
    await tap(find.byTooltip('Przywróć termin'));
    await tap(find.text('Obecność'));
    expect(find.textContaining('Obecności: 1'), findsOneWidget);
    expect(find.text('Do uzupełnienia (1)'), findsNothing);
    await tap(find.byTooltip('Opcje wpisu'));
    await tap(find.text('Zajęcia się nie odbyły'));
    expect(find.text('Wpis ręczny'), findsNothing);
    await tap(find.text('Nie odbyły się (1)'));
    await tap(find.byTooltip('Przywróć termin'));
    await tap(find.text('Nieobecność'));
    expect(find.textContaining('Nieobecności: 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('exclude and restore a portal absence after refresh',
      (tester) async {
    final db = _Db();
    WebViewPlatform.instance = _TestWebViewPlatform(result: {
      ..._result,
      'rows': [
        ['Metody numeryczne, CW, grupa 7\n26/27Z', 'Brak obecności']
      ]
    });
    await tester.pumpWidget(_app(AttendanceScreen(), db));
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Metody numeryczne'));
    await tap(find.byTooltip('Opcje wpisu'));
    await tap(find.text('Ukryj błędny wpis'));
    expect(find.textContaining('Do uzupełnienia'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tap(find.byTooltip('Odśwież obecności'));
    expect(find.textContaining('Nieobecności: 0'), findsOneWidget);
    await tap(find.text('Metody numeryczne'));
    await tap(find.text('Ukryte z UEK (1)'));
    await tap(find.byTooltip('Opcje wpisu'));
    await tap(find.text('Przywróć wpis UEK'));
    expect(find.textContaining('Nieobecności: 1'), findsOneWidget);
  });

  testWidgets(
      'expands newest semester and keeps older subject details separate',
      (tester) async {
    final platform = _TestWebViewPlatform(result: {
      ..._result,
      'rows': [
        ['$_subject, CW, grupa 1\n25/26L - MAT', 'Brak obecności'],
        ['$_subject, LAB, grupa 2\n26/27Z - MAT', 'Zarejestrowano'],
      ],
    });
    WebViewPlatform.instance = platform;
    await tester.pumpWidget(_app(AttendanceScreen()));
    await tester.pumpAndSettle();
    expect(find.text(_subject), findsOneWidget);
    expect(find.text('Semestr zimowy 2026/2027'), findsOneWidget);
    await tester.tap(find.text(_subject));
    await tester.pumpAndSettle();
    expect(find.text('LAB, grupa 2 · 26/27Z - MAT'), findsOneWidget);
    expect(find.textContaining('CW, grupa 1'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Semestr letni 2025/2026'));
    await tester.pumpAndSettle();
    expect(find.text(_subject), findsNWidgets(2));
    await tester.tap(find.text(_subject).last);
    await tester.pumpAndSettle();
    expect(find.text('CW, grupa 1 · 25/26L - MAT'), findsOneWidget);
    expect(find.textContaining('LAB, grupa 2'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('loads attendance on startup while the tab is still hidden',
      (tester) async {
    final platform = _TestWebViewPlatform(simulateLogin: true);
    WebViewPlatform.instance = platform;
    final tab = ValueNotifier(0);
    addTearDown(tab.dispose);
    await tester.pumpWidget(_app(ValueListenableBuilder<int>(
      valueListenable: tab,
      builder: (context, index, _) => IndexedStack(
        index: index,
        children: [const Text('Plan dnia'), AttendanceScreen()],
      ),
    )));

    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
    tab.value = 1;
    await tester.pumpAndSettle();

    expect(find.text(_subject), findsOneWidget);
    expect(find.text('Nie udało się pobrać obecności.'), findsNothing);
    expect(platform.controller.loads, 1);
    expect(platform.controller.logins, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one refresh displays attendance after an initial load error',
      (tester) async {
    final platform = _TestWebViewPlatform(failFirstLoad: true);
    WebViewPlatform.instance = platform;
    await tester.pumpWidget(_app(AttendanceScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Nie udało się pobrać danych'), findsOneWidget);

    await tester.tap(find.byTooltip('Odśwież obecności'));
    await tester.pumpAndSettle();

    expect(find.text(_subject), findsOneWidget);
    expect(find.text('Nie udało się pobrać obecności.'), findsNothing);
    expect(platform.controller.loads, 2);
    expect(tester.takeException(), isNull);
  });
}
