import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/validation.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';

class ReminderFormScreen extends ConsumerStatefulWidget {
  const ReminderFormScreen({super.key, this.existing});

  final ReminderRow? existing;

  @override
  ConsumerState<ReminderFormScreen> createState() => _ReminderFormScreenState();
}

class _ReminderFormScreenState extends ConsumerState<ReminderFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _notes;
  String? _farmId;
  late DateTime _dueAt;
  bool _saving = false;
  String? _dueError;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    final r = widget.existing;
    _title = TextEditingController(text: r?.title ?? '');
    _notes = TextEditingController(text: r?.notes ?? '');
    _farmId = r?.farmId;
    final current = r?.dueAt.toLocal();
    final now = DateTime.now();
    _dueAt = (current != null && current.isAfter(now))
        ? current
        : now.add(const Duration(hours: 1));
  }

  @override
  void dispose() {
    _title.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dueAt,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(now.year + 5),
      helpText: 'Select reminder date',
    );
    if (picked == null) return;
    setState(() {
      _dueAt = DateTime(picked.year, picked.month, picked.day, _dueAt.hour, _dueAt.minute);
      _dueError = null;
    });
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_dueAt),
      helpText: 'Select reminder time',
    );
    if (picked == null) return;
    setState(() {
      _dueAt = DateTime(_dueAt.year, _dueAt.month, _dueAt.day, picked.hour, picked.minute);
      _dueError = null;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final formOk = _formKey.currentState?.validate() ?? false;
    String? dueError;
    if (!_dueAt.isAfter(DateTime.now())) {
      dueError = 'Choose a date and time in the future.';
    }
    setState(() {
      _dueError = dueError;
      _saveError = null;
    });
    if (!formOk || dueError != null) return;
    setState(() => _saving = true);
    final scheduler = ref.read(reminderSchedulerProvider);
    try {
      String result;
      if (widget.existing == null) {
        final granted = await scheduler.requestPermissionOnce();
        await scheduler.create(
          farmId: _farmId,
          title: _title.text,
          notes: _notes.text,
          dueAt: _dueAt,
        );
        result = granted ? 'saved' : 'saved_no_permission';
      } else {
        await scheduler.update(
          widget.existing!.id,
          farmId: _farmId,
          title: _title.text,
          notes: _notes.text,
          dueAt: _dueAt,
        );
        result = 'saved';
      }
      if (mounted) Navigator.of(context).pop(result);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = 'The reminder could not be saved on this device. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.existing != null;
    final farms = ref.watch(farmsProvider).valueOrNull ?? const <FarmRow>[];
    final validFarm = farms.any((f) => f.id == _farmId) ? _farmId : null;

    return Scaffold(
      appBar: AgriAppBar(title: editing ? 'Edit reminder' : 'New reminder'),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
          children: [
            AppTextField(
              controller: _title,
              label: 'Reminder',
              hint: 'e.g. Check tomato leaves for early blight',
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.next,
              validator: (v) => validateRequired(v, label: 'Reminder', maxLength: 160),
            ),
            const SizedBox(height: 14),
            AppDropdown<String>(
              label: 'Farm (optional)',
              value: validFarm,
              hint: 'No specific farm',
              items: [
                const DropdownMenuItem<String>(value: null, child: Text('No specific farm')),
                ...farms.map((f) => DropdownMenuItem(value: f.id, child: Text(f.name))),
              ],
              onChanged: (value) => setState(() => _farmId = value),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: _pickDate,
                    borderRadius: BorderRadius.circular(10),
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Due date',
                        suffixIcon: Icon(Icons.calendar_today_outlined, size: 17),
                      ),
                      child: Text(
                        formatDate(_dueAt),
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 14),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: InkWell(
                    onTap: _pickTime,
                    borderRadius: BorderRadius.circular(10),
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        labelText: 'Time',
                        suffixIcon: Icon(Icons.schedule_outlined, size: 18),
                      ),
                      child: Text(
                        formatTime(_dueAt),
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 14),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (_dueError != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _dueError!,
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.red),
                ),
              ),
            const SizedBox(height: 14),
            AppTextField(
              controller: _notes,
              label: 'Notes (optional)',
              hint: 'Anything to remember when the reminder rings',
              maxLines: 4,
              maxLength: 2000,
              textCapitalization: TextCapitalization.sentences,
              validator: (v) => validateOptionalMaxLength(v, label: 'Notes', maxLength: 2000),
            ),
            const SizedBox(height: 14),
            const InlineNotice(
              tone: NoticeTone.info,
              message: 'The reminder is saved offline and scheduled as a local notification on this device. '
                  'Delivery timing can vary with battery-saving settings.',
            ),
            if (_saveError != null) ...[
              const SizedBox(height: 14),
              InlineNotice(tone: NoticeTone.error, message: _saveError!),
            ],
          ],
        ),
      ),
      bottomNavigationBar: PrimaryActionBar(
        child: PrimaryButton(
          label: editing ? 'Save changes' : 'Save reminder',
          icon: Icons.notifications_active_outlined,
          loading: _saving,
          onPressed: _save,
        ),
      ),
    );
  }
}
