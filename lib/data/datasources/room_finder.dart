import 'dart:async';

import 'auth_service.dart';
import 'plan_cas_session.dart';
import 'plan_directory.dart';
import 'room_availability.dart';

class RoomBuilding {
  const RoomBuilding(this.name, {this.uri, this.rooms = const []});
  final String name;
  final Uri? uri;
  final List<PlanTarget> rooms;
}

class RoomResult {
  const RoomResult(this.building, this.room, this.plan);
  final String building;
  final PlanTarget room;
  final RoomAvailability? plan;
}

class RoomProgress {
  const RoomProgress(this.total,
      {this.result, this.unavailableBuilding, this.loading});
  final int total;
  final RoomResult? result;
  final String? unavailableBuilding;
  final String? loading;
}

/// Lives only while the finder is open. Reuse plans when changing the time,
/// but never persist personal timetable data or a failed response.
class RoomFinder {
  RoomFinder(this.directory);
  final PlanDirectory directory;
  final _cache = <(String, int), (DateTime, RoomAvailability)>{};

  Future<Credentials> _credentials() async =>
      await directory.auth.getCredentials() ??
      (throw const PlanLoginException('Zaloguj się ponownie.'));

  Future<String> _fetch(Uri uri, Credentials credentials) =>
      directory.remote.fetchAuthenticatedPlanHtml(
        uri: uri,
        username: credentials.username,
        password: credentials.password,
      );

  Future<PlanDirectoryPage> _page(Uri uri, Credentials credentials) async =>
      PlanDirectory.parse(await _fetch(uri, credentials), uri, PlanKind.room);

  Future<List<RoomBuilding>> buildings() async {
    final credentials = await _credentials();
    var page = await _page(PlanDirectory.base, credentials);
    if (page.targets.isEmpty &&
        page.categories.length == 1 &&
        foldSearch(page.categories.values.single).contains('sale')) {
      page = await _page(page.categories.keys.single, credentials);
    }
    final result = [
      for (final entry in page.categories.entries)
        RoomBuilding(entry.value, uri: entry.key),
      if (page.targets.isNotEmpty)
        RoomBuilding('Sale z wykazu głównego', rooms: page.targets),
    ]..sort((a, b) => foldSearch(a.name).compareTo(foldSearch(b.name)));
    if (result.isEmpty) {
      throw const FormatException('Nie znaleziono wykazu sal.');
    }
    return result;
  }

  Stream<RoomProgress> check(List<RoomBuilding> buildings, int period,
      {required bool Function() cancelled, bool refresh = false}) async* {
    final credentials = await _credentials();
    final rooms = <String, (String, PlanTarget)>{};
    for (final building in buildings) {
      if (cancelled()) return;
      yield RoomProgress(rooms.length, loading: building.name);
      if (cancelled()) return;
      try {
        final targets = building.uri == null
            ? building.rooms
            : (await _page(building.uri!, credentials)).targets;
        final valid = targets.where((t) =>
            RegExp(r'^\d+$').hasMatch(t.uri.queryParameters['id'] ?? ''));
        if (valid.isEmpty) throw const FormatException('Brak wykazu sal.');
        for (final room in valid) {
          rooms.putIfAbsent(room.key, () => (building.name, room));
        }
      } on PlanLoginException {
        rethrow;
      } on TimeoutException {
        rethrow;
      } catch (_) {
        yield RoomProgress(rooms.length, unavailableBuilding: building.name);
      }
    }

    var fetched = 0;
    for (final (building, room) in rooms.values) {
      if (cancelled()) return;
      final key = (room.key, period);
      final cached = _cache[key];
      RoomAvailability? plan;
      if (!refresh &&
          cached != null &&
          DateTime.now().difference(cached.$1) < const Duration(minutes: 5)) {
        plan = cached.$2;
      } else {
        _cache.remove(key);
        // Keep CAS requests serialized with the rest of the app.
        if (fetched > 0 && fetched % 3 == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
        if (cancelled()) return;
        fetched++;
        final uri = PlanDirectory.base.replace(queryParameters: {
          'typ': 'S',
          'id': room.uri.queryParameters['id']!,
          'okres': '$period',
        });
        try {
          final source = await _fetch(uri, credentials);
          if (cancelled()) return;
          plan = RoomPlanParser.parse(source, period);
          _cache[key] = (DateTime.now(), plan);
        } on FormatException {
          // A malformed timetable is unknown. A CAS or network error instead
          // ends the scan, retaining the already checked rooms.
        }
      }
      yield RoomProgress(rooms.length,
          result: RoomResult(building, room, plan));
    }
  }
}
