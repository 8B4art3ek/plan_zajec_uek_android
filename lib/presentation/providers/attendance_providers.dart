import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/datasources/attendance_journal.dart';
import '../../domain/entities/schedule_entry.dart';
import 'providers.dart';

final attendancePlanProvider =
    FutureProvider.autoDispose<List<ScheduleEntry>>((ref) async {
  ref.watch(refreshInfoProvider);
  final groups = ref.watch(groupsProvider.future);
  final filters = ref.watch(subjectFiltersProvider.future);
  final repo = ref.watch(scheduleRepositoryProvider);
  final (allGroups, allFilters) = await (groups, filters).wait;
  final enabled =
      allGroups.where((g) => g.isEnabled).map((g) => g.groupId).toSet();
  final hidden = {
    for (final f in allFilters)
      if (f.isHidden) (f.groupId, f.subject)
  };
  return (await repo.getSavedEntries())
      .where((e) =>
          enabled.contains(e.groupId) &&
          !hidden.contains((e.groupId, e.subject)))
      .toList();
});

final attendanceJournalProvider =
    AsyncNotifierProvider.autoDispose<JournalNotifier, AttendanceJournal>(
        JournalNotifier.new);

class JournalNotifier extends AutoDisposeAsyncNotifier<AttendanceJournal> {
  String? _key;
  bool _saving = false;

  @override
  Future<AttendanceJournal> build() async {
    final repo = ref.watch(scheduleRepositoryProvider);
    final credentials = await ref.watch(credentialsProvider.future);
    if (credentials == null) throw StateError('Brak konta');
    final key = AttendanceJournal.storageKey(credentials.username);
    final journal = AttendanceJournal.decode(await repo.getAppSetting(key));
    _key = key;
    return journal;
  }

  Future<void> save(
      AttendanceJournal Function(AttendanceJournal) update) async {
    if (_saving || state.isLoading || !state.hasValue || _key == null) {
      throw StateError('Dziennik niedostępny');
    }
    final key = _key!;
    final next = update(state.requireValue);
    final link = ref.keepAlive();
    _saving = true;
    try {
      await ref
          .read(scheduleRepositoryProvider)
          .setAppSetting(key, next.encode());
      if (_key == key && !state.isLoading) state = AsyncData(next);
    } finally {
      _saving = false;
      link.close();
    }
  }
}
