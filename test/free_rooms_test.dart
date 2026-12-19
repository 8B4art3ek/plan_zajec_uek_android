import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plan_zajec_uek/core/theme/app_theme.dart';
import 'package:plan_zajec_uek/data/datasources/auth_service.dart';
import 'package:plan_zajec_uek/data/datasources/plan_directory.dart';
import 'package:plan_zajec_uek/data/datasources/room_finder.dart';
import 'package:plan_zajec_uek/data/datasources/room_availability.dart';
import 'package:plan_zajec_uek/data/datasources/schedule_remote_datasource.dart';
import 'package:plan_zajec_uek/presentation/providers/providers.dart';
import 'package:plan_zajec_uek/presentation/providers/search_providers.dart';
import 'package:plan_zajec_uek/presentation/screens/search/free_rooms_screen.dart';

const header =
    '<table><tr><th>Termin</th><th>Dzień, godzina</th><th>Przedmiot</th><th>Typ</th></tr>';
const period =
    '<select name="okres"><option selected value="3">01.10.2026 - 21.02.2027</option></select>';
const empty = '<tr><td colspan="4">Brak zajęć</td></tr>';
const lesson =
    '<tr><td>12/01/2027</td><td>Wt 08:00 – 09:30</td><td></td><td>Rezerwacja</td></tr>';
final day = DateTime(2027, 1, 12);
RoomSlot slot(int start, int end) => (day: day, start: start, end: end);

class _Auth extends AuthService {
  @override
  Future<Credentials?> getCredentials() async =>
      const Credentials(username: 'test', password: 'test');
}

RoomFinder finder(List<Uri> requests) {
  final remote = ScheduleRemoteDatasource(client: MockClient((request) async {
    requests.add(request.url);
    final params = request.url.queryParameters;
    final page = switch (params['id'] ?? params['bud']) {
      null => '''<a href="?typ=S&amp;bud=a">Pawilon A</a>
      <button onclick="window.open('index.php?typ=S&amp;bud=b')">Pawilon B</button>
      <a href="https://example.org/index.php?typ=S&amp;bud=c">Inny</a>''',
      'a' => '''<a href="?typ=S&amp;id=1">101</a>
      <a href="?typ=S&amp;id=2">102</a>
      <a href="?typ=S&amp;id=2">102</a>
      <a href="?typ=S&amp;id=3">103</a>''',
      'b' => '<div>Nie ma wykazu</div>',
      '1' => '$period$header$empty</table>',
      '2' => '$period$header$lesson</table>',
      _ => '<table></table>',
    };
    return http.Response.bytes(utf8.encode(page), 200,
        headers: {'content-type': 'text/html; charset=utf-8'});
  }));
  addTearDown(remote.close);
  return RoomFinder(PlanDirectory(remote, _Auth()));
}

void main() {
  test('reservations, boundary times, dates and common availability', () {
    final plan = RoomPlanParser.parse('$period$header$lesson</table>', 3);
    expect(plan.status(slot(450, 480)), RoomStatus.free);
    expect(plan.status(slot(450, 481)), RoomStatus.busy);
    expect(plan.status(slot(500, 530)), RoomStatus.busy);
    expect(plan.status(slot(570, 630)), RoomStatus.free);
    final outside = (day: DateTime(2027, 2, 22), start: 480, end: 570);
    expect(plan.forSlots([slot(570, 610), outside]), RoomStatus.unknown);
    expect(plan.forSlots([slot(570, 610), slot(450, 500)]), RoomStatus.busy);
    expect(plan.forSlots([slot(570, 610), slot(450, 480)]), RoomStatus.free);
  });

  test('merged date, time and notes do not hide bookings', () {
    final plan = RoomPlanParser.parse('''$header
    <tr><td rowspan="0">2027-01-12</td><td rowspan="2">8:00-9:30</td><td>A</td><td>B</td></tr>
    <tr><td colspan="2" class="uwagi">Uwagi</td></tr>
    <tr><td>10:00−11:30</td><td colspan="2">Rezerwacja</td></tr></table>''', 3);
    expect(plan.events.length, 2);
    expect(plan.status(slot(605, 620)), RoomStatus.busy);
    expect(plan.bounds, isNull);
    expect(plan.status(slot(690, 700)), RoomStatus.free);
    expect(plan.status((day: DateTime(2027, 6), start: 480, end: 520)),
        RoomStatus.unknown);
  });

  test('unverified or contradictory plans never imply a free room', () {
    for (final source in [
      '',
      header,
      '$header$lesson$empty',
      '$header<tr><td>Brak danych</td></tr>',
      '$header$lesson<tr><td>zły wiersz</td></tr>',
      '$header${lesson.replaceFirst("08:00", "29:00")}',
      '$header${lesson.replaceFirst("12/01", "32/01")}',
      '${period.replaceFirst('value="3"', 'value="4"')}$header$lesson',
      '${period.replaceFirst("21.02.2027", "02.01.2027")}$header$lesson',
    ]) {
      expect(() => RoomPlanParser.parse(source, 3), throwsFormatException,
          reason: source);
    }
  });

  test(
      'catalogue follows selected buildings, deduplicates and caches by period',
      () async {
    final requests = <Uri>[];
    final search = finder(requests);
    final buildings = await search.buildings();
    expect(buildings.map((b) => b.name), ['Pawilon A', 'Pawilon B']);
    final results =
        await search.check(buildings, 3, cancelled: () => false).toList();
    expect(results.map((p) => p.unavailableBuilding).whereType<String>(),
        ['Pawilon B']);
    expect(results.last.total, 3);
    final rooms = results.map((p) => p.result).whereType<RoomResult>().toList();
    expect(rooms.map((r) => r.plan?.status(slot(480, 570))),
        [RoomStatus.free, RoomStatus.busy, null]);
    await search
        .check([buildings.first], 3, cancelled: () => false).drain<void>();
    expect(requests.where((uri) => uri.queryParameters['id'] == '1').length, 1);
    expect(requests.where((uri) => uri.queryParameters['id'] == '3').length, 2);
    await search.check([buildings.first], 3,
        cancelled: () => false, refresh: true).drain<void>();
    expect(requests.where((uri) => uri.queryParameters['id'] == '1').length, 2);
    expect(
        requests.where((uri) => uri.queryParameters['bud'] == 'b').length, 1);
    expect(
        requests.every((uri) => uri.host == PlanDirectory.base.host), isTrue);
  });

  test('stopping after one result does not queue remaining rooms', () async {
    final requests = <Uri>[];
    final search = finder(requests);
    var stopped = false;
    await for (final event in search.check(await search.buildings(), 3,
        cancelled: () => stopped)) {
      if (event.result != null) stopped = true;
    }
    expect(
        requests.where((uri) => uri.queryParameters.containsKey('id')).length,
        1);
  });

  test('rejects a redirect to another room', () async {
    final remote = ScheduleRemoteDatasource(
        client: MockClient((request) async =>
            request.url.queryParameters['id'] == '1'
                ? http.Response('', 302,
                    headers: {'location': '?typ=S&id=2&okres=3'})
                : http.Response('ok', 200)));
    addTearDown(remote.close);
    await expectLater(
        remote.fetchAuthenticatedPlanHtml(
            uri: PlanDirectory.base.resolve('?typ=S&id=1&okres=3'),
            username: 'test',
            password: 'test'),
        throwsFormatException);
  });

  testWidgets('multiple slots, status filters and day changes use one scan',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final requests = <Uri>[];
    final service = finder(requests);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          roomFinderProvider.overrideWithValue(service),
          selectedDateProvider.overrideWith((ref) => day),
        ],
        child: MaterialApp(
            theme: AppTheme.themeFor(AppThemeKind.midnight),
            home: const FreeRoomsScreen())));
    await tester.pumpAndSettle();
    expect(find.text('Wszystkie (2)'), findsOneWidget);
    await tester.tap(find.text('Dodaj termin'));
    await tester.pumpAndSettle();
    final button = find.text('Szukaj wolnych sal');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Wolne (1)'), findsOneWidget);
    expect(find.text('101'), findsOneWidget);
    expect(find.text('Zajęte (1)'), findsOneWidget);
    await tester.tap(find.text('Zajęte (1)'));
    await tester.pumpAndSettle();
    expect(find.text('102'), findsOneWidget);
    expect(find.textContaining('12.01.2027  ·  08:00–09:30'), findsOneWidget);
    await tester.tap(find.text('Niezweryfikowane (1)'));
    await tester.pumpAndSettle();
    expect(find.text('103'), findsOneWidget);
    await tester.tap(find.text('Wszystkie terminy'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('13.01.2027').last);
    await tester.pumpAndSettle();
    expect(find.text('Wolne (2)'), findsOneWidget);
    expect(
        requests.where((uri) => uri.queryParameters.containsKey('id')).length,
        3);
    expect(tester.takeException(), isNull);
  });
}
