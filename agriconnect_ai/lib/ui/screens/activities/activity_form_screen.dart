import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/formatting.dart';
import '../../../core/validation.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';
import 'activity_meta.dart';

class ActivityFormScreen extends ConsumerStatefulWidget {
  const ActivityFormScreen({super.key, this.initialFarmId, this.existing});

  final String? initialFarmId;
  final ActivityRow? existing;

  @override
  ConsumerState<ActivityFormScreen> createState() => _ActivityFormScreenState();
}

class _ActivityFormScreenState extends ConsumerState<ActivityFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _notes;
  String? _farmId;
  String? _cropId;
  late String _type;
  late DateTime _performedAt;
  bool _saving = false;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    final a = widget.existing;
    _title = TextEditingController(text: a?.title ?? '');
    _notes = TextEditingController(text: a?.notes ?? '');
    _farmId = a?.farmId ?? widget.initialFarmId;
    _cropId = a?.cropId;
    _type = activityTypes.contains(a?.type) ? a!.type : 'scouting';
    _performedAt = (a?.performedAt ?? DateTime.now()).toLocal();
  }

  @override
  void dispose() {
    _title.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _performedAt,
      firstDate: DateTime(DateTime.now().year - 5),
      lastDate: DateTime(DateTime.now().year + 2),
      helpText: 'Select activity date',
    );
    if (picked == null) return;
    setState(() {
      _performedAt = DateTime(picked.year, picked.month, picked.day, _performedAt.hour, _performedAt.minute);
    });
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_performedAt),
      helpText: 'Select activity time',
    );
    if (picked == null) return;
    setState(() {
      _performedAt = DateTime(
        _performedAt.year,
        _performedAt.month,
        _performedAt.day,
        picked.hour,
        picked.minute,
      );
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_farmId == null) {
      setState(() => _saveError = 'Choose the farm where this activity happened.');
      return;
    }
    setState(() {
      _saving = true;
      _saveError = null;
    });
    final repo = ref.read(farmRepositoryProvider);
    try {
      if (widget.existing == null) {
        await repo.createActivity(
          farmId: _farmId!,
          cropId: _cropId,
          type: _type,
          title: _title.text,
          notes: _notes.text,
          performedAt: _performedAt,
        );
      } else {
        await repo.updateActivity(
          widget.existing!.id,
          farmId: _farmId!,
          cropId: _cropId,
          type: _type,
          title: _title.text,
          notes: _notes.text,
          performedAt: _performedAt,
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = 'The activity could not be saved on this device. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.existing != null;
    final farms = ref.watch(farmsProvider).valueOrNull ?? const <FarmRow>[];
    final crops = ref.watch(cropsProvider(_farmId)).valueOrNull ?? const <CropRow>[];
    final validFarm = farms.any((f) => f.id == _farmId) ? _farmId : null;
    final validCrop = crops.any((c) => c.id == _cropId) ? _cropId : null;

    return Scaffold(
      appBar: AgriAppBar(title: editing ? 'Edit activity' : 'Log activity'),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
          children: [
            if (farms.isEmpty)
              const Padding(
                padding: EdgeInsets.only(bottom: 14),
                child: InlineNotice(
                  tone: NoticeTone.warning,
                  title: 'Add a farm first',
                  message: 'Activities belong to a farm. Create a farm in the Farms tab, then come back to log work.',
                ),
              ),
            AppDropdown<String>(
              label: 'Farm',
              value: validFarm,
              hint: 'Choose a farm',
              items: farms.map((f) => DropdownMenuItem(value: f.id, child: Text(f.name))).toList(),
              onChanged: (value) => setState(() {
                _farmId = value;
                _cropId = null;
                _saveError = null;
              }),
              validator: (v) => v == null ? 'Choose a farm.' : null,
            ),
            const SizedBox(height: 14),
            AppDropdown<String>(
              label: 'Crop (optional)',
              value: validCrop,
              hint: crops.isEmpty ? 'No crops on this farm yet' : 'No specific crop',
              enabled: crops.isNotEmpty,
              items: [
                const DropdownMenuItem<String>(value: null, child: Text('No specific crop')),
                ...crops.map((c) => DropdownMenuItem(value: c.id, child: Text(c.name))),
              ],
              onChanged: (value) => setState(() => _cropId = value),
            ),
            const SizedBox(height: 14),
            AppDropdown<String>(
              label: 'Activity type',
              value: _type,
              items: activityTypes
                  .map((t) => DropdownMenuItem(value: t, child: Text(activityTypeLabel(t))))
                  .toList(),
              onChanged: (value) {
                if (value != null) setState(() => _type = value);
              },
            ),
            const SizedBox(height: 14),
            AppTextField(
              controller: _title,
              label: 'What did you do?',
              hint: 'e.g. Applied organic fertilizer to Block A',
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.next,
              validator: (v) => validateRequired(v, label: 'Activity title', maxLength: 160),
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
                        labelText: 'Date',
                        suffixIcon: Icon(Icons.calendar_today_outlined, size: 17),
                      ),
                      child: Text(
                        formatDate(_performedAt),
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
                        formatTime(_performedAt),
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 14),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            AppTextField(
              controller: _notes,
              label: 'Notes (optional)',
              hint: 'Rate used, weather, or what you noticed',
              maxLines: 4,
              maxLength: 2000,
              textCapitalization: TextCapitalization.sentences,
              validator: (v) => validateOptionalMaxLength(v, label: 'Notes', maxLength: 2000),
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
          label: editing ? 'Save changes' : 'Save activity',
          icon: Icons.check,
          loading: _saving,
          onPressed: farms.isEmpty ? null : _save,
        ),
      ),
    );
  }
}
