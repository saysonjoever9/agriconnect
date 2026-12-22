import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/validation.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';

class FarmFormScreen extends ConsumerStatefulWidget {
  const FarmFormScreen({super.key, this.existing});

  final FarmRow? existing;

  @override
  ConsumerState<FarmFormScreen> createState() => _FarmFormScreenState();
}

class _FarmFormScreenState extends ConsumerState<FarmFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _location;
  late final TextEditingController _latitude;
  late final TextEditingController _longitude;
  late final TextEditingController _size;
  late final TextEditingController _notes;
  bool _saving = false;
  String? _coordsError;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    final f = widget.existing;
    _name = TextEditingController(text: f?.name ?? '');
    _location = TextEditingController(text: f?.location ?? '');
    _latitude = TextEditingController(text: f?.latitude?.toString() ?? '');
    _longitude = TextEditingController(text: f?.longitude?.toString() ?? '');
    _size = TextEditingController(text: f?.sizeHectares?.toString() ?? '');
    _notes = TextEditingController(text: f?.notes ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _location.dispose();
    _latitude.dispose();
    _longitude.dispose();
    _size.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final formOk = _formKey.currentState?.validate() ?? false;
    final latText = _latitude.text.trim();
    final lonText = _longitude.text.trim();
    String? coordsError;
    if (latText.isNotEmpty != lonText.isNotEmpty) {
      coordsError = 'Enter both latitude and longitude, or leave both blank.';
    }
    setState(() {
      _coordsError = coordsError;
      _saveError = null;
    });
    if (!formOk || coordsError != null) return;
    setState(() => _saving = true);
    final repo = ref.read(farmRepositoryProvider);
    try {
      final lat = parseOptionalDouble(latText);
      final lon = parseOptionalDouble(lonText);
      final size = parseOptionalDouble(_size.text);
      if (widget.existing == null) {
        await repo.createFarm(
          name: _name.text,
          location: _location.text,
          latitude: lat,
          longitude: lon,
          sizeHectares: size,
          notes: _notes.text,
        );
      } else {
        await repo.updateFarm(
          widget.existing!.id,
          name: _name.text,
          location: _location.text,
          latitude: lat,
          longitude: lon,
          sizeHectares: size,
          notes: _notes.text,
        );
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = 'The farm could not be saved on this device. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.existing != null;
    return Scaffold(
      appBar: AgriAppBar(title: editing ? 'Edit farm' : 'Add farm'),
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
          children: [
            const Text(
              'Farm details are stored on this device first and sync to your account when you are online.',
              style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.5, color: AppColors.muted),
            ),
            const SizedBox(height: 16),
            AppTextField(
              controller: _name,
              label: 'Farm name',
              hint: 'e.g. Riverside Farm',
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              validator: (v) => validateRequired(v, label: 'Farm name', maxLength: 120),
            ),
            const SizedBox(height: 14),
            AppTextField(
              controller: _location,
              label: 'Barangay, town, or province (optional)',
              hint: 'e.g. Los Baños, Laguna',
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              validator: (v) => validateOptionalMaxLength(v, label: 'Location', maxLength: 200),
            ),
            const SizedBox(height: 14),
            AppTextField(
              controller: _size,
              label: 'Farm size in hectares (optional)',
              hint: 'e.g. 1.5',
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              validator: (v) => validateOptionalNumber(v, label: 'Farm size', min: 0.0001, max: 100000, allowZero: false),
            ),
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: AppTextField(
                    controller: _latitude,
                    label: 'Latitude (optional)',
                    hint: 'e.g. 14.1699',
                    keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                    textInputAction: TextInputAction.next,
                    validator: (v) => validateOptionalNumber(v, label: 'Latitude', min: -90, max: 90),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: AppTextField(
                    controller: _longitude,
                    label: 'Longitude (optional)',
                    hint: 'e.g. 121.2441',
                    keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                    textInputAction: TextInputAction.next,
                    validator: (v) => validateOptionalNumber(v, label: 'Longitude', min: -180, max: 180),
                  ),
                ),
              ],
            ),
            if (_coordsError != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _coordsError!,
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.red),
                ),
              ),
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Coordinates are used for the weather screen and assistant context. Enter both, or leave both blank.',
                style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.4, color: AppColors.muted),
              ),
            ),
            const SizedBox(height: 14),
            AppTextField(
              controller: _notes,
              label: 'Notes (optional)',
              hint: 'Soil type, irrigation, or anything useful to remember',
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
          label: editing ? 'Save changes' : 'Save farm',
          icon: Icons.check,
          loading: _saving,
          onPressed: _save,
        ),
      ),
    );
  }
}
