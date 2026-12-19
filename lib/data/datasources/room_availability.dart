import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'plan_directory.dart';

typedef RoomSlot = ({DateTime day, int start, int end});
typedef PeriodBounds = ({DateTime first, DateTime last});

enum RoomStatus { free, busy, unknown }

class RoomAvailability {
  const RoomAvailability(this.events, this.bounds, this.period);
  final Set<RoomSlot> events;
  final PeriodBounds? bounds;
  final int period;

  Iterable<RoomSlot> conflicts(RoomSlot slot) => events.where(
      (e) => e.day == slot.day && e.start < slot.end && slot.start < e.end);

  RoomStatus status(RoomSlot slot) {
    final range = bounds;
    if (range != null &&
        (slot.day.isBefore(range.first) || slot.day.isAfter(range.last))) {
      return RoomStatus.unknown;
    }
    if (conflicts(slot).isNotEmpty) {
      return RoomStatus.busy;
    }
    // Only the winter 2026/27 fallback supplied with the UEK script is known.
    // It may be used for a tentative result, never for a confirmed one.
    if (range == null &&
        (period != 3 ||
            slot.day.isBefore(DateTime(2026, 10)) ||
            slot.day.isAfter(DateTime(2027, 2, 21)))) {
      return RoomStatus.unknown;
    }
    return RoomStatus.free;
  }

  RoomStatus forSlots(Iterable<RoomSlot> slots) {
    final states = slots.map(status).toSet();
    if (states.contains(RoomStatus.busy)) return RoomStatus.busy;
    if (states.length == 1 && states.contains(RoomStatus.free)) {
      return RoomStatus.free;
    }
    return RoomStatus.unknown;
  }
}

/// Occupancy needs all rows, including reservations, language placeholders
/// and merged cells. Never infer availability from an empty parse.
class RoomPlanParser {
  static final _date =
      RegExp(r'\b(?:\d{4}-\d{2}-\d{2}|\d{1,2}[./]\d{1,2}[./]\d{4})\b');
  static final _hours =
      RegExp(r'\b(\d{1,2}):(\d{2})\s*[-–—−]\s*(\d{1,2}):(\d{2})\b');

  static DateTime _day(String raw) {
    final parts = raw.split(RegExp(r'[-./]')).map(int.parse).toList();
    final iso = raw.contains('-');
    final d = parts[iso ? 2 : 0], m = parts[1], y = parts[iso ? 0 : 2];
    final result = DateTime(y, m, d);
    if (result.day != d || result.month != m || result.year != y) {
      throw const FormatException('Niepoprawna data zajęć.');
    }
    return result;
  }

  static int _minutes(RegExpMatch match, int i) {
    final h = int.parse(match[i]!);
    final m = int.parse(match[i + 1]!);
    if (h > 23 || m > 59) throw const FormatException('Niepoprawna godzina.');
    return 60 * h + m;
  }

  static PeriodBounds? _bounds(Document doc, int period) {
    final selected = doc
        .querySelector('select[name="okres"] option[selected]')
        ?.attributes['value'];
    if (selected != null && selected.isNotEmpty && selected != '$period') {
      throw const FormatException('UEK zwrócił inny okres.');
    }
    for (final item in doc.querySelectorAll(
        'select[name="okres"] option[value="$period"], a[href]')) {
      if (item.localName == 'a' &&
          Uri.tryParse(item.attributes['href']!)?.queryParameters['okres'] !=
              '$period') {
        continue;
      }
      final dates = _date.allMatches(item.text).toList();
      if (dates.length != 2) continue;
      final first = _day(dates.first[0]!);
      final last = _day(dates.last[0]!);
      if (last.isBefore(first)) throw const FormatException('Błędny okres.');
      return (first: first, last: last);
    }
    return null;
  }

  static List<Element> _cells(Element row) => row.children
      .where((c) => c.localName == 'td' || c.localName == 'th')
      .toList();

  static RoomAvailability parse(String source, int period) {
    final doc = html.parse(source);
    final bounds = _bounds(doc, period);
    final events = <RoomSlot>{};
    var explicitlyEmpty = false;
    for (final table in doc.querySelectorAll('table')) {
      int? dateColumn, timeColumn;
      Map<int, (String, int)> spans = {};
      Element? group;
      for (final row in table.querySelectorAll('tr')) {
        // Do not mix rows from nested tables or separate tbody sections.
        if (row.parent != table && row.parent?.parent != table) continue;
        if (row.parent != group) {
          group = row.parent;
          spans.clear();
        }
        final cells = _cells(row);
        final heads = cells.map((c) => foldSearch(c.text)).toList();
        if (heads.contains('termin') && heads.contains('przedmiot')) {
          dateColumn = heads.indexOf('termin');
          timeColumn =
              heads.indexWhere((h) => h.contains('godzin') || h == 'dzien');
          if (timeColumn < 0) {
            throw const FormatException('Brak kolumny godzin.');
          }
          spans.clear();
          continue;
        }
        if (dateColumn == null || timeColumn == null) continue;
        final values = <int, String>{};
        final next = <int, (String, int)>{};
        for (final e in spans.entries) {
          values[e.key] = e.value.$1;
          if (e.value.$2 != 1) next[e.key] = (e.value.$1, e.value.$2 - 1);
        }
        spans = next;
        final text = heads.join(' ').trim();
        if (text.isEmpty) continue;
        if (text.startsWith('brak zajec') ||
            text.startsWith('nie znaleziono zajec')) {
          if (_date.hasMatch(text) || _hours.hasMatch(text)) {
            throw const FormatException('Sprzeczne dane sali.');
          }
          explicitlyEmpty = true;
          continue;
        }
        if (text.startsWith('brak danych') || text.startsWith('blad')) {
          throw const FormatException('Brak danych sali.');
        }
        var col = 0;
        for (final cell in cells) {
          while (values.containsKey(col)) {
            col++;
          }
          final width = (int.tryParse(cell.attributes['colspan'] ?? '') ?? 1)
              .clamp(1, 1000);
          final height = int.tryParse(cell.attributes['rowspan'] ?? '') ?? 1;
          final value = cell.text.replaceAll('\u200b', '');
          for (var n = 0; n < width; n++, col++) {
            if (values.containsKey(col)) {
              throw const FormatException('Błędne komórki.');
            }
            values[col] = value;
            // A zero span continues until the end of the current row group.
            if (height == 0 || height > 1) spans[col] = (value, height - 1);
          }
        }
        final dm = _date.firstMatch(values[dateColumn] ?? '');
        final hm = _hours.firstMatch(values[timeColumn] ?? '');
        if (dm == null || hm == null) {
          if (cells.length == 1 &&
              !_date.hasMatch(text) &&
              !_hours.hasMatch(text) &&
              (row.querySelector('.uwagi') != null ||
                  text.startsWith('uwag') ||
                  text.startsWith('zajecia odby') ||
                  text.startsWith('zajecia odbeda') ||
                  (events.isNotEmpty && values.length >= 4))) {
            continue;
          }
          throw const FormatException('Nieczytelny wiersz planu.');
        }
        final day = _day(dm[0]!);
        final start = _minutes(hm, 1), end = _minutes(hm, 3);
        if (start >= end ||
            (bounds != null &&
                (day.isBefore(bounds.first) || day.isAfter(bounds.last)))) {
          throw const FormatException('Błędny termin.');
        }
        events.add((day: day, start: start, end: end));
      }
    }
    if (events.isEmpty != explicitlyEmpty) {
      throw const FormatException('Brak potwierdzonego planu sali.');
    }
    return RoomAvailability(events, bounds, period);
  }
}
