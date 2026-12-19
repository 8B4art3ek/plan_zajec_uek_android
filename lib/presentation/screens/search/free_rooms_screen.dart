import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/app_failure.dart';
import '../../../core/date_labels.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/datasources/room_availability.dart';
import '../../../data/datasources/room_finder.dart';
import '../../../data/repositories/schedule_repository_impl.dart';
import '../../providers/providers.dart';
import '../../providers/search_providers.dart';
import '../../widgets/app_scroll_view.dart';
import 'search_screen.dart';

String _time(int minutes) =>
    '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';
String _date(DateTime day) => DateFormat('dd.MM.yyyy').format(day);
String _label(RoomSlot slot) =>
    '${_date(slot.day)}  ·  ${_time(slot.start)}–${_time(slot.end)}';

class FreeRoomsScreen extends ConsumerStatefulWidget {
  const FreeRoomsScreen({super.key});
  @override
  ConsumerState<FreeRoomsScreen> createState() => _FreeRoomsScreenState();
}

class _FreeRoomsScreenState extends ConsumerState<FreeRoomsScreen> {
  final _slots = <RoomSlot>[];
  int _period = ScheduleRepository.defaultPlanPeriod;
  Set<RoomBuilding>? _selection;

  @override
  void initState() {
    super.initState();
    final selected = ref.read(selectedDateProvider);
    final day = DateUtils.dateOnly(selected);
    final now = DateTime.now();
    final start = DateUtils.isSameDay(now, day)
        ? ((now.hour * 60 + now.minute) ~/ 15 * 15).clamp(0, 22 * 60)
        : 8 * 60;
    _slots.add((day: day, start: start, end: start + 90));
  }

  Future<void> _pickDay(int index) async {
    final old = _slots[index];
    final day = await showDatePicker(
      context: context,
      initialDate: old.day,
      firstDate: DateTime(old.day.year - 5),
      lastDate: DateTime(old.day.year + 5, 12, 31),
      helpText: 'Wybierz dzień',
      cancelText: 'Anuluj',
      confirmText: 'Wybierz',
    );
    if (day == null || !mounted) return;
    setState(() => _slots[index] = (day: day, start: old.start, end: old.end));
  }

  Future<void> _pickTime(int index, bool start) async {
    final old = _slots[index];
    final minutes = start ? old.start : old.end;
    final value = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60),
      helpText: start ? 'Początek' : 'Koniec',
      cancelText: 'Anuluj',
      confirmText: 'Wybierz',
      hourLabelText: 'Godzina',
      minuteLabelText: 'Minuty',
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!),
    );
    if (value == null || !mounted) return;
    final time = value.hour * 60 + value.minute;
    setState(() => _slots[index] = (
          day: old.day,
          start: start ? time : old.start,
          end: start ? old.end : time
        ));
  }

  Future<void> _chooseBuildings(List<RoomBuilding> all) async {
    final selected = {...?_selection};
    if (_selection == null) selected.addAll(all);
    final result = await showModalBottomSheet<Set<RoomBuilding>>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (context) => StatefulBuilder(
            builder: (context, update) => SafeArea(
                child: FractionallySizedBox(
                    heightFactor: .82,
                    child: Column(children: [
                      CheckboxListTile(
                        title: const Text('Wszystkie budynki'),
                        value: selected.length == all.length,
                        onChanged: (value) => update(() {
                          if (value == true) {
                            selected.addAll(all);
                          } else {
                            selected.clear();
                          }
                        }),
                      ),
                      const Divider(height: 1),
                      Expanded(
                          child: ListView(children: [
                        for (final building in all)
                          CheckboxListTile(
                              title: Text(building.name),
                              value: selected.contains(building),
                              onChanged: (value) => update(() {
                                    if (value == true) {
                                      selected.add(building);
                                    } else {
                                      selected.remove(building);
                                    }
                                  })),
                      ])),
                      Padding(
                          padding: const EdgeInsets.all(16),
                          child: SizedBox(
                              width: double.infinity,
                              child: ElevatedButton(
                                onPressed: selected.isEmpty
                                    ? null
                                    : () => Navigator.pop(context, selected),
                                child: Text('Zastosuj (${selected.length})'),
                              ))),
                    ])))));
    if (result != null && mounted) {
      setState(() => _selection = result.length == all.length ? null : result);
    }
  }

  Widget _slot(int index) {
    final slot = _slots[index];
    return Card(
        margin: const EdgeInsets.only(bottom: 10),
        child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 4, 10, 12),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                    child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading:
                            const Icon(Icons.calendar_today_outlined, size: 20),
                        title: Text(_date(slot.day)),
                        subtitle: Text(polishWeekday(slot.day)),
                        onTap: () => _pickDay(index))),
                if (_slots.length > 1)
                  IconButton(
                      tooltip: 'Usuń termin',
                      onPressed: () => setState(() => _slots.removeAt(index)),
                      icon: const Icon(Icons.close_rounded)),
              ]),
              Row(children: [
                for (final start in [true, false]) ...[
                  if (!start) const SizedBox(width: 10),
                  Expanded(
                      child: InkWell(
                          onTap: () => _pickTime(index, start),
                          child: InputDecorator(
                              decoration: InputDecoration(
                                  labelText: start ? 'Od' : 'Do'),
                              child: Text(_time(start ? slot.start : slot.end),
                                  style:
                                      Theme.of(context).textTheme.bodyLarge)))),
                ],
              ]),
              if (slot.start >= slot.end)
                Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text('Koniec musi być później niż początek.',
                        style: TextStyle(color: AppColors.error))),
            ])));
  }

  @override
  Widget build(BuildContext context) {
    final catalogue = ref.watch(roomBuildingsProvider);
    final all = catalogue.valueOrNull ?? const <RoomBuilding>[];
    final buildings =
        _selection == null ? all : all.where(_selection!.contains).toList();
    final valid =
        _slots.every((slot) => slot.start < slot.end) && buildings.isNotEmpty;
    return Scaffold(
      appBar: AppBar(title: const Text('Wolne sale')),
      body: SafeArea(
          child: AppScrollView(
              child: ListView(padding: const EdgeInsets.all(16), children: [
        Text('Kiedy potrzebujesz sali?',
            style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        for (var i = 0; i < _slots.length; i++) _slot(i),
        Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
                icon: const Icon(Icons.add_rounded),
                label: const Text('Dodaj termin'),
                onPressed: () => setState(() {
                      final last = _slots.last;
                      _slots.add((
                        day: DateTime(
                            last.day.year, last.day.month, last.day.day + 1),
                        start: last.start,
                        end: last.end
                      ));
                    }))),
        const SizedBox(height: 16),
        if (catalogue.isLoading) const LinearProgressIndicator(),
        if (catalogue.hasError) ...[
          Text(
              'Nie udało się pobrać wykazu budynków. ${AppFailure.from(catalogue.error!).message}'),
          TextButton(
              onPressed: () {
                setState(() => _selection = null);
                ref.invalidate(roomBuildingsProvider);
              },
              child: const Text('Ponów pobieranie')),
        ] else
          ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.apartment_rounded),
              title: const Text('Budynki'),
              subtitle: Text(all.isEmpty
                  ? 'Pobieranie wykazu…'
                  : _selection == null
                      ? 'Wszystkie (${all.length})'
                      : buildings.map((b) => b.name).join(', ')),
              trailing: const Icon(Icons.expand_more_rounded),
              onTap: all.isEmpty ? null : () => _chooseBuildings(all)),
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
            initialValue: _period,
            decoration: const InputDecoration(labelText: 'Okres planu UEK'),
            items: [
              for (final p in ScheduleRepository.planPeriods)
                DropdownMenuItem(value: p, child: Text('Okres $p'))
            ],
            onChanged: (p) {
              if (p != null) setState(() => _period = p);
            }),
        const SizedBox(height: 20),
        ElevatedButton.icon(
            icon: const Icon(Icons.search_rounded),
            label: const Text('Szukaj wolnych sal'),
            onPressed: !valid
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => _RoomResults(
                        finder: ref.read(roomFinderProvider),
                        buildings: buildings,
                        slots: _slots.toSet().toList(),
                        period: _period)))),
        const SizedBox(height: 12),
        Text(
            'Sprawdzamy zajęcia i rezerwacje widoczne w planie UEK. Wynik nie gwarantuje dostępu do sali.',
            style: Theme.of(context).textTheme.bodyMedium),
      ]))),
    );
  }
}

class _RoomResults extends StatefulWidget {
  const _RoomResults(
      {required this.finder,
      required this.buildings,
      required this.slots,
      required this.period});
  final RoomFinder finder;
  final List<RoomBuilding> buildings;
  final List<RoomSlot> slots;
  final int period;
  @override
  State<_RoomResults> createState() => _RoomResultsState();
}

class _RoomResultsState extends State<_RoomResults> {
  final _rooms = <RoomResult>[];
  final _missing = <String>[];
  RoomStatus _filter = RoomStatus.free;
  int _slot = -1;
  int _total = 0;
  bool _running = false;
  int _run = 0;
  String? _building;
  String? _problem;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check({bool refresh = false}) async {
    final run = ++_run;
    bool cancelled() => !mounted || run != _run;
    setState(() {
      _rooms.clear();
      _missing.clear();
      _building = null;
      _problem = null;
      _total = 0;
      _running = true;
    });
    try {
      await for (final progress in widget.finder.check(
          widget.buildings, widget.period,
          cancelled: cancelled, refresh: refresh)) {
        if (cancelled()) return;
        setState(() {
          _building = progress.loading;
          _total = progress.total;
          if (progress.result != null) _rooms.add(progress.result!);
          if (progress.unavailableBuilding != null) {
            _missing.add(progress.unavailableBuilding!);
          }
        });
      }
    } catch (error) {
      if (!cancelled()) {
        final failure = AppFailure.from(error);
        setState(() => _problem = '${failure.title}. ${failure.message}');
      }
    } finally {
      if (!cancelled()) setState(() => _running = false);
    }
  }

  void _stop() => setState(() {
        _run++;
        _running = false;
        _problem = 'Przerwano sprawdzanie. Wyniki są częściowe.';
      });

  static const _names = {
    RoomStatus.free: 'Wolne',
    RoomStatus.busy: 'Zajęte',
    RoomStatus.unknown: 'Niezweryfikowane',
  };

  @override
  Widget build(BuildContext context) {
    final slots = _slot < 0 ? widget.slots : [widget.slots[_slot]];
    final groups = {for (final s in RoomStatus.values) s: <RoomResult>[]};
    for (final room in _rooms) {
      groups[room.plan?.forSlots(slots) ?? RoomStatus.unknown]!.add(room);
    }
    final shown = groups[_filter]!;
    final tentative =
        _filter == RoomStatus.free && shown.any((r) => r.plan?.bounds == null);
    final checked = 'Sprawdzono ${_rooms.length} z $_total sal';
    final (color, icon) = switch (_filter) {
      RoomStatus.free => (AppColors.success, Icons.check_circle_outline),
      RoomStatus.busy => (AppColors.error, Icons.block_rounded),
      RoomStatus.unknown => (AppColors.warning, Icons.help_outline),
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Wyniki wyszukiwania'), actions: [
        if (_running)
          IconButton(
              tooltip: 'Zatrzymaj',
              icon: const Icon(Icons.stop_circle_outlined),
              onPressed: _stop)
        else
          IconButton(
              tooltip: 'Odśwież wyniki',
              icon: const Icon(Icons.refresh),
              onPressed: () => _check(refresh: true)),
      ]),
      body: SafeArea(
          child: AppScrollView(
              child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        itemCount: shown.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.slots.length == 1)
                    Text(_label(widget.slots.single),
                        style: Theme.of(context).textTheme.titleLarge)
                  else
                    DropdownButtonFormField<int>(
                        initialValue: _slot,
                        isExpanded: true,
                        decoration:
                            const InputDecoration(labelText: 'Dostępność'),
                        items: [
                          const DropdownMenuItem(
                              value: -1, child: Text('Wszystkie terminy')),
                          for (var i = 0; i < widget.slots.length; i++)
                            DropdownMenuItem(
                                value: i,
                                child: Text(_label(widget.slots[i]),
                                    overflow: TextOverflow.ellipsis)),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _slot = v);
                        }),
                  const SizedBox(height: 12),
                  Text(_running && _building != null
                      ? 'Pobieram sale · $_building'
                      : _running && _total == 0
                          ? 'Pobieram wykaz sal…'
                          : checked),
                  if (_running) ...[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                        value: _building != null || _total == 0
                            ? null
                            : _rooms.length / _total),
                  ],
                  if (_problem != null || _missing.isNotEmpty)
                    Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                            [
                              if (_problem != null) _problem!,
                              if (_missing.isNotEmpty)
                                'Brak wykazu sal: ${_missing.join(', ')}.',
                            ].join('\n'),
                            style: TextStyle(color: AppColors.warning))),
                  const SizedBox(height: 14),
                  Wrap(spacing: 8, children: [
                    for (final s in RoomStatus.values)
                      ChoiceChip(
                          label: Text('${_names[s]} (${groups[s]!.length})'),
                          selected: _filter == s,
                          selectedColor: Theme.of(context).colorScheme.primary,
                          labelStyle: _filter == s
                              ? TextStyle(
                                  color:
                                      Theme.of(context).colorScheme.onPrimary)
                              : null,
                          showCheckmark: false,
                          onSelected: (_) => setState(() => _filter = s)),
                  ]),
                  if (tentative)
                    const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                            '* UEK nie potwierdził zakresu dat okresu. Sprawdź plan sali.')),
                  if (_filter == RoomStatus.free &&
                      _slot == -1 &&
                      slots.length > 1)
                    const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child:
                            Text('Tylko sale wolne we wszystkich terminach.')),
                  if (!_running && shown.isEmpty)
                    Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Text(_rooms.isEmpty
                            ? 'Nie uzyskano wyników. Spróbuj odświeżyć.'
                            : _filter == RoomStatus.free
                                ? 'Brak wolnych sal wśród sprawdzonych.'
                                : 'Brak sal z tym statusem.')),
                  const SizedBox(height: 10),
                ]);
          }
          final result = shown[index - 1];
          final plan = result.plan;
          final details = [result.building];
          if (_filter == RoomStatus.unknown) {
            final bounds = plan?.bounds;
            details.add(plan == null
                ? 'Nie udało się odczytać planu'
                : bounds == null
                    ? 'Nie potwierdzono zakresu dat'
                    : 'Poza okresem ${_date(bounds.first)}–${_date(bounds.last)}');
          } else if (_filter == RoomStatus.busy && plan != null) {
            final conflicts = slots.expand(plan.conflicts).toSet().toList()
              ..sort((a, b) => a.day == b.day
                  ? a.start.compareTo(b.start)
                  : a.day.compareTo(b.day));
            details.addAll(conflicts.map((event) => slots.length > 1
                ? _label(event)
                : '${_time(event.start)}–${_time(event.end)}'));
          }
          final suffix =
              _filter == RoomStatus.free && result.plan?.bounds == null
                  ? ' *'
                  : '';
          return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: Icon(icon,
                    color: AppColors.readableAccent(color, AppColors.surface)),
                title: Text('${result.room.name}$suffix'),
                subtitle: Text(details.join('\n')),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => TargetScheduleScreen(
                        target: result.room,
                        initialPeriod: widget.period,
                        initialDays: slots.map((slot) => slot.day).toSet()))),
              ));
        },
      ))),
    );
  }
}
