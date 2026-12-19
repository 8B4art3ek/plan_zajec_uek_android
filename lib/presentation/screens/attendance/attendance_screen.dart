import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../data/datasources/attendance_journal.dart';
import '../../../domain/entities/schedule_entry.dart';
import '../../providers/attendance_providers.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../core/theme/app_theme.dart';
import '../../../data/datasources/attendance_loader.dart';
import '../../../data/datasources/attendance_parser.dart';
import '../../../data/datasources/uek_login_script.dart';
import '../../providers/providers.dart';
import '../../widgets/app_scroll_view.dart';
import '../../widgets/failure_view.dart';
import 'attendance_qr_screen.dart';

const _attendanceUrl =
    'https://portal.uek.krakow.pl/dashboard/obecnosci/mojeObecnosci';

const _attendanceSnapshotScript = r'''
(() => {
  const clean = (value) => String(value || '').split('\n')
    .map((line) => line.replace(/\s+/g, ' ').trim())
    .filter(Boolean).join('\n');
  const passwordInput = document.querySelector('input[type="password"]');
  const tables = Array.from(document.querySelectorAll('table'))
    .map((table) => {
      const headerCells = Array.from(table.querySelectorAll('thead th'));
      const firstRowHeaders = headerCells.length
        ? headerCells
        : Array.from(table.querySelectorAll('tr:first-child th'));
      const headers = firstRowHeaders.map((cell) => clean(cell.innerText || cell.textContent));
      const rows = Array.from(table.querySelectorAll('tbody tr')).map((row) =>
        Array.from(row.querySelectorAll('td')).map((cell) => clean(cell.innerText || cell.textContent))
      ).filter((row) => row.length === headers.length && row.some(Boolean));
      const isEmpty = Boolean(table.querySelector('.dataTables_empty, .dt-empty')) ||
        Array.from(table.querySelectorAll('tbody td[colspan]')).some((cell) =>
          /brak (danych|obecności|wpisów)|nie znaleziono/i.test(cell.innerText || cell.textContent || '')
        );
      return { headers, rows, isEmpty };
    })
    .filter((table) =>
      table.headers.some((header) => /identyfikator|przedmiot/i.test(header)) &&
      table.headers.some((header) => /status/i.test(header))
    )
    .sort((a, b) => b.rows.length - a.rows.length);
  const attendanceTable = tables[0] || { headers: [], rows: [] };
  const currentPage = Number(new URL(location.href).searchParams.get('page') || 1);
  const nextPages = Array.from(document.querySelectorAll('a[href]'))
    .map((link) => { try { return new URL(link.href, location.href); } catch (_) { return null; } })
    .filter((url) => url && url.protocol === 'https:' &&
      url.hostname === 'portal.uek.krakow.pl' &&
      url.pathname === '/dashboard/obecnosci/mojeObecnosci' &&
      (!url.port || url.port === '443') && !url.username && !url.password &&
      Number(url.searchParams.get('page') || 1) > currentPage)
    .sort((a, b) => Number(a.searchParams.get('page')) - Number(b.searchParams.get('page')));
  return JSON.stringify({
    title: document.title || '',
    url: location.href,
    documentId: String(performance.timeOrigin),
    isReady: document.readyState !== 'loading',
    isLogin: Boolean(passwordInput),
    isEmpty: Boolean(attendanceTable.isEmpty),
    headers: attendanceTable.headers,
    rows: attendanceTable.rows,
    nextPageUrl: nextPages.length ? nextPages[0].href : null,
  });
})()
''';

class AttendanceScreen extends ConsumerStatefulWidget {
  AttendanceScreen({super.key});

  @override
  ConsumerState<AttendanceScreen> createState() => _AttendanceScreenState();
}

class _AttendanceScreenState extends ConsumerState<AttendanceScreen> {
  late final WebViewController _controller;
  late final AttendanceLoader _loader;
  final _parser = AttendanceParser();

  @override
  void initState() {
    super.initState();
    _controller = WebViewController();
    final ready = _configureWebView();
    _loader = AttendanceLoader(
      firstPage: Uri.parse(_attendanceUrl),
      readCredentials: () => ref.read(authServiceProvider).getCredentials(),
      openPage: (forceReload) async {
        await ready;
        if (forceReload) await _controller.clearCache();
        await _controller.loadRequest(
          Uri.parse(_attendanceUrl),
          headers: forceReload
              ? const {'Cache-Control': 'no-cache', 'Pragma': 'no-cache'}
              : const {},
        );
      },
      openNextPage: (url) async {
        await ready;
        await _controller.loadRequest(url);
      },
      readSnapshot: () async => _parser.parseWebViewResult(
        await _controller
            .runJavaScriptReturningResult(_attendanceSnapshotScript),
      ),
      submitLogin: (credentials) async =>
          await _controller.runJavaScriptReturningResult(
            buildUekLoginScript(credentials),
          ) ==
          true,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_loader.load());
    });
  }

  Future<void> _configureWebView() async {
    await _controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    await _controller.setBackgroundColor(AppColors.background);
  }

  Future<void> _scanAttendance() async {
    final uri = await Navigator.of(context).push<Uri>(
        MaterialPageRoute(builder: (_) => const AttendanceQrScreen()));
    if (uri == null || !mounted) return;
    await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => AttendanceRegistrationScreen(url: uri)));
    if (mounted) unawaited(_loader.load(forceReload: true));
  }

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final journal = ref.watch(attendanceJournalProvider);
    final plan = ref.watch(attendancePlanProvider);
    return ListenableBuilder(
      listenable: _loader,
      builder: (context, _) {
        final state = _loader.state;
        final snapshot = state.snapshot;
        final entries = plan.valueOrNull ?? const <ScheduleEntry>[];
        final courses = (journal.valueOrNull ?? const AttendanceJournal())
            .merge(snapshot, entries);
        final semesters = <String?, List<CourseAttendance>>{};
        for (final course in courses) {
          semesters.putIfAbsent(course.course.semester, () => []).add(course);
        }
        Future<void> refresh() async {
          ref.invalidate(attendancePlanProvider);
          if (journal.hasError) ref.invalidate(attendanceJournalProvider);
          await _loader.load(forceReload: true);
        }

        return Scaffold(
          appBar: AppBar(
            title: Text('Moje obecności'),
            actions: [
              IconButton(
                icon: Icon(Icons.refresh_rounded),
                tooltip: 'Odśwież obecności',
                onPressed: state.loading ? null : refresh,
              ),
            ],
          ),
          body: Column(children: [
            Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                        onPressed: _scanAttendance,
                        icon: const Icon(Icons.qr_code_scanner_rounded),
                        label: const Text('Skanuj obecność')))),
            Expanded(
                child: Stack(
              children: [
                Positioned(
                  key: const ValueKey('attendance-webview'),
                  left: 0,
                  bottom: 0,
                  width: 1,
                  height: 1,
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: 0,
                      child: WebViewWidget(controller: _controller),
                    ),
                  ),
                ),
                if (state.loading && courses.isEmpty)
                  Center(child: Text(state.status))
                else if (state.error != null && courses.isEmpty)
                  _AttendanceError(
                      status: state.status,
                      error: state.error!,
                      onRetry: refresh)
                else
                  RefreshIndicator(
                      onRefresh: refresh,
                      child: AppScrollView(
                          child: ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                        children: [
                          if (state.loading) const LinearProgressIndicator(),
                          if (state.error != null)
                            const Text(
                                'Portal UEK jest niedostępny. Pokazano tylko dane lokalne.'),
                          if (journal.hasError)
                            const Text(
                                'Nie udało się odczytać korekt. Odśwież, aby spróbować ponownie.'),
                          if (plan.hasError)
                            const Text(
                                'Nie udało się odczytać przedmiotów z planu.'),
                          if (courses.isEmpty) const Text('Brak obecności.'),
                          for (final group in semesters.entries)
                            ExpansionTile(
                              key: ValueKey(group.key ?? 'unknown-semester'),
                              initiallyExpanded:
                                  group.key == semesters.keys.first,
                              tilePadding: EdgeInsets.zero,
                              shape: const Border(),
                              collapsedShape: const Border(),
                              title: Text(_semesterLabel(group.key)),
                              subtitle:
                                  Text('Przedmioty: ${group.value.length}'),
                              children: [
                                for (final course in group.value)
                                  Card(
                                      child: ListTile(
                                    title: Text(course.course.name),
                                    subtitle: Text([
                                      if (course.items.isNotEmpty)
                                        course.counts,
                                      if (course.pending.isNotEmpty)
                                        'Do uzupełnienia: ${course.pending.length}'
                                      else if (course.items.isEmpty)
                                        'Brak wpisów',
                                    ].join('\n')),
                                    trailing:
                                        const Icon(Icons.chevron_right_rounded),
                                    onTap: () => Navigator.of(context).push(
                                        MaterialPageRoute(
                                            builder: (_) => ListenableBuilder(
                                                listenable: _loader,
                                                builder: (_, __) =>
                                                    AttendanceSubjectScreen(
                                                      subject: AttendanceSubject(
                                                          name: course
                                                              .course.name,
                                                          records: const []),
                                                      semesterLabel:
                                                          _semesterLabel(
                                                              group.key),
                                                      source: course,
                                                      portal: _loader
                                                          .state.snapshot,
                                                    )))),
                                  )),
                              ],
                            ),
                        ],
                      ))),
              ],
            )),
          ]),
        );
      },
    );
  }
}

String _semesterLabel(String? code) =>
    AttendanceSemester(code: code, subjects: const []).label;

enum _Action { present, absent, remove, restore, cancel }

class AttendanceSubjectScreen extends ConsumerWidget {
  const AttendanceSubjectScreen(
      {super.key,
      required this.subject,
      this.semesterLabel,
      this.source,
      this.portal});
  final AttendanceSubject subject;
  final String? semesterLabel;
  final CourseAttendance? source;
  final AttendanceSnapshot? portal;

  Future<void> _save(BuildContext context, WidgetRef ref,
      AttendanceJournal Function(AttendanceJournal) update) async {
    try {
      await ref.read(attendanceJournalProvider.notifier).save(update);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Nie udało się zapisać zmiany. Spróbuj ponownie.')));
      }
    }
  }

  Future<void> _act(BuildContext context, WidgetRef ref, AttendanceItem item,
      _Action action) async {
    if (action == _Action.remove && item.manual) {
      final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                  title: const Text('Usunąć wpis?'),
                  content:
                      Text('${item.record.openedAt} · ${item.record.status}'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Anuluj')),
                    TextButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('Usuń'))
                  ]));
      if (confirmed != true || !context.mounted) return;
    }
    await _save(
        context,
        ref,
        (journal) => switch (action) {
              _Action.restore => journal.restore(item.id),
              _Action.cancel => journal.cancelLesson(item.id),
              _Action.remove => journal.change(item, null),
              _Action.present => journal.change(item, true),
              _Action.absent => journal.change(item, false),
            });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final original = source;
    final journal =
        original == null ? null : ref.watch(attendanceJournalProvider);
    final editable = journal?.asData != null;
    final course = original == null
        ? (CourseAttendance((name: subject.name, semester: null))
          ..items.addAll(subject.records.map((r) => (
                id: '',
                record: r,
                manual: false,
                hidden: false,
                correction: null
              ))))
        : journal?.valueOrNull
                ?.merge(portal, original.lessons)
                .where((c) => c.matches(original.course))
                .firstOrNull ??
            (editable ? CourseAttendance(original.course) : original);
    final groups = <String, List<AttendanceItem>>{};
    final hidden = <AttendanceItem>[];
    for (final item in course.items) {
      final type = item.record.classType;
      if (item.hidden) {
        hidden.add(item);
      } else {
        groups
            .putIfAbsent(type.isEmpty ? 'Inne zajęcia' : type, () => [])
            .add(item);
      }
    }
    Widget card(AttendanceItem i) => _AttendanceRecordCard(
        item: i,
        fromPlan: i.manual && course.slots.any((slot) => slot.id == i.id),
        onAction: editable ? (a) => _act(context, ref, i, a) : null);
    return Scaffold(
      appBar: AppBar(title: Text(subject.name)),
      body: AppScrollView(
          child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
            if (semesterLabel != null)
              Text(semesterLabel!,
                  style: TextStyle(color: AppColors.onSurfaceMuted)),
            if (original != null) ...[
              const SizedBox(height: 8),
              Text(course.counts,
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                  icon: const Icon(Icons.add),
                  label: const Text('Dodaj wpis'),
                  onPressed: !editable
                      ? null
                      : () async {
                          final result = await showDialog<_NewEntry>(
                              context: context,
                              builder: (_) => _AddEntry(course: course));
                          if (result != null && context.mounted) {
                            await _save(
                                context,
                                ref,
                                (j) => j.add(course.course, result.type,
                                    result.time, result.present));
                          }
                        }),
              const SizedBox(height: 6),
              Text(
                  editable
                      ? 'Ręczne zmiany dotyczą tylko tej aplikacji. Portal UEK pozostaje bez zmian.'
                      : 'Edycja lokalna niedostępna.',
                  style: Theme.of(context).textTheme.bodySmall),
            ],
            if (course.pending.isNotEmpty && editable) ...[
              const SizedBox(height: 18),
              Text('Do uzupełnienia (${course.pending.length})',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              const Text('Terminy bez decyzji nie wpływają na frekwencję.'),
              for (final slot in course.pending)
                _PendingMeeting(
                    key: ValueKey(slot.id),
                    slot: slot,
                    onMark: (present) => _save(
                        context,
                        ref,
                        (j) => present == null
                            ? j.cancelLesson(slot.id)
                            : j.add(
                                course.course, slot.type, slot.time, present))),
            ],
            if (course.cancelled.isNotEmpty)
              ExpansionTile(
                key: const ValueKey('cancelled-lessons'),
                tilePadding: EdgeInsets.zero,
                title: Text('Nie odbyły się (${course.cancelled.length})'),
                children: [
                  for (final slot in course.cancelled)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(_slotLabel(slot)),
                      subtitle: Text(slot.type),
                      trailing: IconButton(
                        tooltip: 'Przywróć termin',
                        icon: const Icon(Icons.undo_rounded),
                        onPressed: !editable
                            ? null
                            : () => _save(
                                context, ref, (j) => j.restoreLesson(slot.id)),
                      ),
                    ),
                ],
              ),
            if (groups.isEmpty &&
                course.pending.isEmpty &&
                course.cancelled.isEmpty)
              const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Text('Brak wpisów.')),
            if (groups.isNotEmpty && course.pending.isNotEmpty)
              Padding(
                  padding: const EdgeInsets.only(top: 18),
                  child: Text('Uzupełnione',
                      style: Theme.of(context).textTheme.titleMedium)),
            for (final g in groups.entries) ...[
              if (groups.length > 1)
                Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: Text(g.key,
                        style: Theme.of(context).textTheme.titleMedium)),
              for (final i in g.value)
                Padding(
                    padding: const EdgeInsets.only(top: 10), child: card(i)),
            ],
            if (hidden.isNotEmpty)
              ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text('Ukryte z UEK (${hidden.length})'),
                  children: [for (final i in hidden) card(i)]),
          ])),
    );
  }
}

String _slotLabel(AttendanceSlot slot) {
  final start = DateFormat('dd.MM.yyyy  ·  HH:mm').format(slot.time);
  return slot.end.isEmpty ? start : '$start–${slot.end}';
}

class _PendingMeeting extends StatelessWidget {
  const _PendingMeeting({super.key, required this.slot, required this.onMark});
  final AttendanceSlot slot;
  final ValueChanged<bool?> onMark;

  @override
  Widget build(BuildContext context) => Card(
        margin: const EdgeInsets.only(top: 10),
        child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(_slotLabel(slot),
                      style: Theme.of(context).textTheme.titleMedium),
                  Text(slot.type, style: Theme.of(context).textTheme.bodySmall),
                  const SizedBox(height: 6),
                  Wrap(spacing: 8, children: [
                    for (final present in [true, false])
                      OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                              foregroundColor: AppColors.readableAccent(
                                  present ? AppColors.success : AppColors.error,
                                  AppColors.surface)),
                          icon: Icon(
                              present
                                  ? Icons.check_rounded
                                  : Icons.close_rounded,
                              size: 18),
                          label: Text(present ? 'Obecność' : 'Nieobecność'),
                          onPressed: () => onMark(present)),
                  ]),
                  Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                          style: TextButton.styleFrom(
                              foregroundColor: AppColors.onSurfaceMuted),
                          icon: const Icon(Icons.event_busy_outlined, size: 17),
                          label: const Text('Zajęcia się nie odbyły'),
                          onPressed: () => onMark(null))),
                ])),
      );
}

class _AttendanceRecordCard extends StatelessWidget {
  const _AttendanceRecordCard(
      {required this.item, required this.onAction, required this.fromPlan});
  final bool fromPlan;
  final AttendanceItem item;
  final ValueChanged<_Action>? onAction;
  @override
  Widget build(BuildContext context) {
    final record = item.record;
    final color = item.present
        ? AppColors.success
        : item.absent
            ? AppColors.error
            : AppColors.onSurfaceMuted;
    return Card(
        margin: EdgeInsets.zero,
        child: Padding(
            padding: const EdgeInsets.all(14),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                    child: Text(
                        record.classDetails.isEmpty
                            ? 'Zajęcia'
                            : record.classDetails,
                        style: const TextStyle(fontWeight: FontWeight.w600))),
                if (onAction != null)
                  PopupMenuButton<_Action>(
                      tooltip: 'Opcje wpisu',
                      onSelected: onAction,
                      itemBuilder: (_) => [
                            if (!item.hidden) ...[
                              if (!item.present)
                                const PopupMenuItem(
                                    value: _Action.present,
                                    child: Text('Oznacz obecność')),
                              if (!item.absent)
                                const PopupMenuItem(
                                    value: _Action.absent,
                                    child: Text('Oznacz nieobecność')),
                              if (fromPlan)
                                const PopupMenuItem(
                                    value: _Action.cancel,
                                    child: Text('Zajęcia się nie odbyły')),
                              PopupMenuItem(
                                  value: _Action.remove,
                                  child: Text(item.manual
                                      ? 'Usuń wpis'
                                      : 'Ukryj błędny wpis')),
                            ],
                            if (item.hidden || item.correction != null)
                              const PopupMenuItem(
                                  value: _Action.restore,
                                  child: Text('Przywróć wpis UEK')),
                          ]),
              ]),
              if (!item.manual && record.registeredAt.isNotEmpty) ...[
                _AttendanceValue(
                    icon: Icons.event_available_rounded,
                    label: 'Data rejestracji',
                    value: record.registeredAt),
                const SizedBox(height: 8),
              ],
              _AttendanceValue(
                  icon: Icons.schedule_rounded,
                  label: item.manual ? 'Termin zajęć' : 'Termin otwarcia',
                  value: record.openedAt),
              const SizedBox(height: 10),
              Row(children: [
                Icon(
                    item.present
                        ? Icons.check_circle_rounded
                        : Icons.radio_button_unchecked_rounded,
                    color: color,
                    size: 18),
                const SizedBox(width: 7),
                Expanded(
                    child: Text(
                        item.correction != null
                            ? (item.present ? 'Obecność' : 'Nieobecność')
                            : record.status.isEmpty
                                ? 'Brak statusu'
                                : record.status,
                        style: TextStyle(
                            color: color, fontWeight: FontWeight.w600))),
              ]),
              if (item.manual || item.correction != null)
                Text(
                    item.manual
                        ? 'Wpis ręczny'
                        : 'Korekta lokalna · UEK: ${record.status}',
                    style: Theme.of(context).textTheme.bodySmall),
            ])));
  }
}

typedef _NewEntry = ({DateTime time, String type, bool present});

class _AddEntry extends StatefulWidget {
  const _AddEntry({required this.course});
  final CourseAttendance course;
  @override
  State<_AddEntry> createState() => _AddEntryState();
}

class _AddEntryState extends State<_AddEntry> {
  late DateTime time;
  late String type;
  late final List<String> types;
  late final List<AttendanceSlot> lessons;
  bool present = true;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    lessons = widget.course.slots;
    types = {
      for (final e in lessons) e.type,
      for (final e in widget.course.lessons) e.classType,
      for (final i in widget.course.items) i.record.classType,
      'Ćwiczenia',
      'Wykład',
      'Laboratorium',
      'Lektorat',
      'Inne zajęcia'
    }.where((t) => t.isNotEmpty).toList();
    final suggested = widget.course.pending.firstOrNull ?? lessons.firstOrNull;
    time = suggested?.time ?? now;
    type = suggested?.type ?? types.first;
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Dodaj wpis'),
        scrollable: true,
        content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.course.course.name),
              if (lessons.isNotEmpty)
                PopupMenuButton<int>(
                  tooltip: 'Wybierz z planu',
                  onSelected: (i) => setState(() {
                    time = lessons[i].time;
                    type = lessons[i].type;
                  }),
                  itemBuilder: (_) => [
                    for (final (index, slot) in lessons.indexed)
                      PopupMenuItem(
                          value: index,
                          child: Text(
                              '${DateFormat("dd.MM.yyyy HH:mm").format(slot.time)} · ${slot.type}')),
                  ],
                  child: const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('Wybierz z planu ▾')),
                ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                  key: ValueKey(type),
                  initialValue: type,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Rodzaj zajęć'),
                  items: [
                    for (final t in types)
                      DropdownMenuItem(
                          value: t,
                          child: Text(t, overflow: TextOverflow.ellipsis))
                  ],
                  onChanged: (t) {
                    if (t != null) setState(() => type = t);
                  }),
              TextButton.icon(
                  icon: const Icon(Icons.calendar_today_outlined),
                  label: Text(DateFormat('dd.MM.yyyy').format(time)),
                  onPressed: () async {
                    final picked = await showDatePicker(
                        context: context,
                        initialDate: time,
                        firstDate: DateTime(2000),
                        lastDate: DateTime.now());
                    if (picked != null && mounted) {
                      setState(() => time = DateTime(picked.year, picked.month,
                          picked.day, time.hour, time.minute));
                    }
                  }),
              TextButton.icon(
                  icon: const Icon(Icons.schedule),
                  label: Text(DateFormat('HH:mm').format(time)),
                  onPressed: () async {
                    final picked = await showTimePicker(
                        context: context,
                        initialTime: TimeOfDay.fromDateTime(time),
                        builder: (ctx, child) => MediaQuery(
                            data: MediaQuery.of(ctx)
                                .copyWith(alwaysUse24HourFormat: true),
                            child: child!));
                    if (picked != null && mounted) {
                      setState(() => time = DateTime(time.year, time.month,
                          time.day, picked.hour, picked.minute));
                    }
                  }),
              for (final value in [true, false])
                ChoiceChip(
                    label: Text(value ? 'Obecność' : 'Nieobecność'),
                    selected: present == value,
                    onSelected: (_) => setState(() => present = value)),
              if (widget.course.course.semester != null &&
                  semesterFor(time) != widget.course.course.semester)
                Text(
                    'Wpis trafi do wybranego semestru: ${widget.course.course.semester}.',
                    style: Theme.of(context).textTheme.bodySmall),
              if (widget.course.items.any((i) =>
                  i.manual &&
                  i.record.classType == type &&
                  i.record.openedAt ==
                      DateFormat('dd.MM.yyyy HH:mm').format(time)))
                const Text(
                    'Zapis zmieni istniejący wpis ręczny z tego terminu.'),
            ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Anuluj')),
          FilledButton(
              onPressed: () => Navigator.pop(
                  context, (time: time, type: type, present: present)),
              child: const Text('Zapisz')),
        ],
      );
}

class _AttendanceValue extends StatelessWidget {
  _AttendanceValue({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 17, color: AppColors.onSurfaceMuted),
        SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: AppColors.onSurfaceMuted,
                  fontSize: 11,
                ),
              ),
              Text(
                value.isEmpty ? 'Brak danych' : value,
                style: TextStyle(color: AppColors.onSurface),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AttendanceError extends StatelessWidget {
  _AttendanceError({
    required this.status,
    required this.error,
    required this.onRetry,
  });

  final String status;
  final String error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return FailureView(error: error, onRetry: onRetry);
  }
}
