import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/validation.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';

class CropFormScreen extends ConsumerStatefulWidget {
  const CropFormScreen({super.key, required this.farmId, this.existing});

  final String farmId;
  final CropRow? existing;

  @override
  ConsumerState<CropFormScreen> createState() => _CropFormScreenState();
}

class _CropFormScreenState extends ConsumerState<CropFormScreen> {
  static const _statuses = ['growing', 'flowering', 'fruiting', 'harvested', 'fallow'];

  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _variety;
  late final TextEditingController _area;
  late final TextEditingController _notes;
  late String _status;
  DateTime? _plantedOn;
  DateTime? _harvestOn;
  bool _saving = false;
  String? _dateError;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    final c = widget.existing;
    _name = TextEditingController(text: c?.name ?? '');
    _variety = TextEditingController(text: c?.variety ?? '');
    _area = TextEditingController(text: c?.areaHectares?.toString() ?? '');
    _notes = TextEditingController(text: c?.notes ?? '');
    _status = _statuses.contains(c?.status) ? c!.status : 'growing';
    _plantedOn = c?.plantedOn;
    _harvestOn = c?.expectedHarvestOn;
  }

  @override
  void dispose() {
    _name.dispose();
    _variety.dispose();
    _area.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _pickDate({required bool planted}) async {
    final now = DateTime.now();
    final initial = (planted ? _plantedOn : _harvestOn) ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 5),
      helpText: planted ? 'Select planting date' : 'Select expected harvest date',
    );
    if (picked == null) return;
    setState(() {
      if (planted) {
        _plantedOn = picked;
      } else {
        _harvestOn = picked;
      }
      _dateError = null;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final formOk = _formKey.currentState?.validate() ?? false;
    String? dateError;
    if (_plantedOn != null && _harvestOn != null && _harvestOn!.isBefore(_plantedOn!)) {
      dateError = 'Expected harvest date cannot be before the planting date.';
    }
    setState(() {
      _dateError = dateError;
      _saveError = null;
    });
    if (!formOk || dateError != null) return;
    setState(() => _saving = true);
    final repo = ref.read(farmRepositoryProvider);
    try {
      final area = parseOptionalDouble(_area.text);
      if (widget.existing == null) {
        await repo.createCrop(
          farmId: widget.farmId,
          name: _name.text,
          variety: _variety.text,
          areaHectares: area,
          plantedOn: _plantedOn,
          expectedHarvestOn: _harvestOn,
          status: _status,
          notes: _notes.text,
        );
      } else {
        await repo.updateCrop(
          widget.existing!.id,
          name: _name.text,
          variety: _variety.text,
          areaHectares: area,
          plantedOn: _plantedOn,
          expectedHarvestOn: _harvestOn,
          status: _status,
          notes: _notes.text,
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = 'The crop could not be saved on this device. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.existing != null;
    return Scaffold(
      appBar: AgriAppBar(title: editing ? 'Edit crop' : 'Add crop'),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
          children: [
            AppTextField(
              controller: _name,
              label: 'Crop name',
              hint: 'e.g. Tomato, Rice, Eggplant',
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              validator: (v) => validateRequired(v, label: 'Crop name', maxLength: 100),
            ),
            const SizedBox(height: 14),
            AppTextField(
              controller: _variety,
              label: 'Variety (optional)',
              hint: 'e.g. Diamante Max',
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              validator: (v) => validateOptionalMaxLength(v, label: 'Variety', maxLength: 100),
            ),
            const SizedBox(height: 14),
            AppTextField(
              controller: _area,
              label: 'Planted area in hectares (optional)',
              hint: 'e.g. 0.5',
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              validator: (v) => validateOptionalNumber(v, label: 'Area', min: 0.0001, max: 100000, allowZero: false),
            ),
            const SizedBox(height: 14),
            AppDropdown<String>(
              label: 'Crop stage',
              value: _status,
              items: _statuses
                  .map((s) => DropdownMenuItem(value: s, child: Text(s[0].toUpperCase() + s.substring(1))))
                  .toList(),
              onChanged: (v) {
                if (v != null) setState(() => _status = v);
              },
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _DateField(
                    label: 'Planted on',
                    value: _plantedOn,
                    onTap: () => _pickDate(planted: true),
                    onClear: _plantedOn == null ? null : () => setState(() => _plantedOn = null),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _DateField(
                    label: 'Expected harvest',
                    value: _harvestOn,
                    onTap: () => _pickDate(planted: false),
                    onClear: _harvestOn == null ? null : () => setState(() => _harvestOn = null),
                  ),
                ),
              ],
            ),
            if (_dateError != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _dateError!,
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.red),
                ),
              ),
            const SizedBox(height: 14),
            AppTextField(
              controller: _notes,
              label: 'Notes (optional)',
              hint: 'Seed source, fertilizer plan, or observations',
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
          label: editing ? 'Save changes' : 'Save crop',
          icon: Icons.check,
          loading: _saving,
          onPressed: _save,
        ),
      ),
    );
  }
}

class _DateField extends StatelessWidget {
  const _DateField({required this.label, required this.value, required this.onTap, this.onClear});

  final String label;
  final DateTime? value;
  final VoidCallback onTap;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: label,
          suffixIcon: onClear == null
              ? const Icon(Icons.calendar_today_outlined, size: 17)
              : IconButton(
                  tooltip: 'Clear date',
                  icon: const Icon(Icons.close, size: 17),
                  onPressed: onClear,
                ),
        ),
        child: Text(
          value == null ? 'Not set' : formatDate(value),
          style: TextStyle(
            fontFamily: 'Inter',
            fontSize: 14,
            color: value == null ? AppColors.muted : AppColors.ink,
          ),
        ),
      ),
    );
  }
}
