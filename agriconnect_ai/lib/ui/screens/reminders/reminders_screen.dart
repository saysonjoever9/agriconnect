import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/utils/time_utils.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';
import 'reminder_form_screen.dart';

class RemindersScreen extends ConsumerWidget {
  const RemindersScreen({super.key});

  Future<void> _openForm(BuildContext context, WidgetRef ref, {ReminderRow? existing}) async {
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => ReminderFormScreen(existing: existing)),
    );
    if (!context.mounted || result == null) return;
    if (result == 'saved_no_permission') {
      showAppSnack(
        context,
        'Reminder saved, but notifications are disabled. Allow notifications in system settings to get alerts.',
      );
    } else {
      showAppSnack(
        context,
        existing == null ? 'Reminder saved and scheduled on this device.' : 'Reminder updated on this device.',
      );
    }
  }

  Future<void> _toggle(WidgetRef ref, ReminderRow reminder, bool value) async {
    try {
      await ref.read(reminderSchedulerProvider).setCompleted(reminder.id, value);
    } catch (_) {
      // The list is driven by SQLite; if the write fails, the old state stays.
    }
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, ReminderRow reminder) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete reminder?',
      message: '“${reminder.title}” will be removed and its scheduled notification cancelled.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    await ref.read(reminderSchedulerProvider).delete(reminder.id);
    if (context.mounted) showAppSnack(context, 'Reminder deleted.');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remindersAsync = ref.watch(remindersProvider);
    final farms = ref.watch(farmsProvider).valueOrNull ?? const <FarmRow>[];
    final farmNames = {for (final f in farms) f.id: f.name};
    final now = nowUtc();

    return Scaffold(
      appBar: const AgriAppBar(title: 'Reminders'),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _openForm(context, ref),
        backgroundColor: AppColors.green,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add_alarm),
        label: const Text('New reminder'),
      ),
      body: remindersAsync.when(
        loading: () => const LoadingView(message: 'Loading reminders…'),
        error: (e, _) => ErrorRetryView(
          message: 'Reminders could not be opened. Try again.',
          onRetry: () => ref.invalidate(remindersProvider),
        ),
        data: (reminders) {
          if (reminders.isEmpty) {
            return Column(
              children: [
                Expanded(
                  child: EmptyState(
                    icon: Icons.alarm_outlined,
                    title: 'No reminders yet',
                    message: 'Set reminders for watering, fertilizing, scouting, or harvest. '
                        'They stay on this device and ring as local notifications.',
                    actionLabel: 'Create a reminder',
                    onAction: () => _openForm(context, ref),
                  ),
                ),
              ],
            );
          }
          final open = reminders.where((r) => !r.completed).toList();
          final done = reminders.where((r) => r.completed).toList();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
            children: [
              const InlineNotice(
                tone: NoticeTone.info,
                message: 'Reminders work offline and are scheduled as local notifications. '
                    'Phone battery-saving settings may delay alerts by a few minutes.',
              ),
              const SizedBox(height: 16),
              if (open.isNotEmpty) ...[
                SectionHeader(title: 'Upcoming & open (${open.length})'),
                ...open.map((r) => _ReminderTile(
                      reminder: r,
                      farmName: r.farmId == null ? null : farmNames[r.farmId],
                      overdue: r.dueAt.isBefore(now),
                      onToggle: (v) => _toggle(ref, r, v),
                      onTap: () => _openForm(context, ref, existing: r),
                      onDelete: () => _delete(context, ref, r),
                    )),
                const SizedBox(height: 10),
              ],
              if (done.isNotEmpty) ...[
                SectionHeader(title: 'Completed (${done.length})'),
                ...done.map((r) => _ReminderTile(
                      reminder: r,
                      farmName: r.farmId == null ? null : farmNames[r.farmId],
                      overdue: false,
                      onToggle: (v) => _toggle(ref, r, v),
                      onTap: () => _openForm(context, ref, existing: r),
                      onDelete: () => _delete(context, ref, r),
                    )),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _ReminderTile extends StatelessWidget {
  const _ReminderTile({
    required this.reminder,
    required this.farmName,
    required this.overdue,
    required this.onToggle,
    required this.onTap,
    required this.onDelete,
  });

  final ReminderRow reminder;
  final String? farmName;
  final bool overdue;
  final ValueChanged<bool> onToggle;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final subtitleParts = <String>[
      formatDateTime(reminder.dueAt),
      ?farmName,
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
        color: reminder.completed ? AppColors.subtleFill : Colors.white,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: reminder.completed,
              activeColor: AppColors.green,
              onChanged: (v) => onToggle(v ?? false),
              semanticLabel: reminder.completed ? 'Mark as not done' : 'Mark as done',
            ),
            Expanded(
              child: InkWell(
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        reminder.title,
                        style: TextStyle(
                          fontFamily: 'Inter',
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: reminder.completed ? AppColors.muted : AppColors.ink,
                          decoration: reminder.completed ? TextDecoration.lineThrough : null,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitleParts.join(' · '),
                        style: TextStyle(
                          fontFamily: 'Inter',
                          fontSize: 12.5,
                          color: overdue && !reminder.completed ? AppColors.red : AppColors.muted,
                          fontWeight: overdue && !reminder.completed ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                      if (overdue && !reminder.completed)
                        const Padding(
                          padding: EdgeInsets.only(top: 3),
                          child: Tag(label: 'Overdue', color: AppColors.red, background: AppColors.redTint),
                        ),
                      if (reminder.notes != null && reminder.notes!.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        Text(
                          reminder.notes!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.4, color: AppColors.ink),
                        ),
                      ],
                      if (reminder.syncState != 'synced') ...[
                        const SizedBox(height: 6),
                        SyncStateTag(syncState: reminder.syncState, syncError: reminder.syncError),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Delete reminder',
              icon: const Icon(Icons.delete_outline, size: 20, color: AppColors.muted),
              onPressed: onDelete,
            ),
          ],
        ),
      ),
    );
  }
}
