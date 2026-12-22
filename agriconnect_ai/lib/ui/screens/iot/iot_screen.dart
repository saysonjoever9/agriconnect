import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../data/repositories/iot_repository.dart';
import '../../../providers.dart';

class IotScreen extends ConsumerStatefulWidget {
  const IotScreen({super.key});

  @override
  ConsumerState<IotScreen> createState() => _IotScreenState();
}

class _IotScreenState extends ConsumerState<IotScreen> {
  late final IotRepository _repo;
  StreamSubscription<IotRealtimeStatus>? _statusSub;
  IotRealtimeStatus _status = IotRealtimeStatus.disconnected;
  String? _statusMessage;
  String? _farmId;
  bool _loading = false;
  String? _error;
  bool _creating = false;

  @override
  void initState() {
    super.initState();
    _repo = ref.read(iotRepositoryProvider);
    _status = _repo.status;
    _statusMessage = _repo.statusMessage;
    _statusSub = _repo.statusStream.listen((status) {
      if (!mounted) return;
      setState(() {
        _status = status;
        _statusMessage = _repo.statusMessage;
      });
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh(connect: true));
  }

  @override
  void dispose() {
    _statusSub?.cancel();
    // Live updates are only streamed while this screen is open.
    _repo.disconnectRealtime();
    super.dispose();
  }

  Future<void> _refresh({bool connect = false}) async {
    if (_loading) return;
    final sync = ref.read(syncControllerProvider);
    if (!sync.isOnline) {
      if (connect) _repo.disconnectRealtime();
      if (mounted) setState(() => _error = null);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _repo.refreshDevices();
      await _repo.refreshReadings(farmId: _farmId);
      final lowData = ref.read(lowDataModeProvider);
      if (connect && mounted && !lowData) {
        unawaited(_repo.connectRealtime());
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Sensor data could not be refreshed right now. Saved readings are still shown.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _addDevice(List<FarmRow> farms) async {
    if (farms.isEmpty) {
      showAppSnack(context, 'Add a farm first. Sensors are linked to a farm.', error: true);
      return;
    }
    final name = TextEditingController();
    String? farmId = _farmId ?? farms.first.id;
    String? error;
    final created = await showDialog<CreatedIotDevice>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          Future<void> submit() async {
            final trimmed = name.text.trim();
            if (trimmed.isEmpty) {
              setDialogState(() => error = 'Enter a sensor name.');
              return;
            }
            if (trimmed.length > 100) {
              setDialogState(() => error = 'Keep the sensor name under 100 characters.');
              return;
            }
            if (_creating) return;
            setDialogState(() {
              _creating = true;
              error = null;
            });
            try {
              final result = await _repo.createDevice(farmId: farmId!, name: trimmed);
              if (dialogContext.mounted) Navigator.of(dialogContext).pop(result);
            } on ApiException catch (e) {
              setDialogState(() {
                _creating = false;
                error = e.message;
              });
            } catch (_) {
              setDialogState(() {
                _creating = false;
                error = 'The sensor could not be registered. Check your connection and try again.';
              });
            }
          }

          return AlertDialog(
            title: const Text('Add a sensor'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Registering a sensor needs internet. You will receive a device key once — enter it in your sensor firmware.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.45, color: AppColors.muted),
                  ),
                  const SizedBox(height: 14),
                  AppDropdown<String>(
                    label: 'Farm',
                    value: farms.any((f) => f.id == farmId) ? farmId : farms.first.id,
                    items: farms.map((f) => DropdownMenuItem(value: f.id, child: Text(f.name))).toList(),
                    onChanged: _creating ? null : (v) => setDialogState(() => farmId = v),
                  ),
                  const SizedBox(height: 12),
                  AppTextField(
                    controller: name,
                    label: 'Sensor name',
                    hint: 'e.g. Greenhouse soil probe',
                    textCapitalization: TextCapitalization.sentences,
                    enabled: !_creating,
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 10),
                    Text(error!, style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.red)),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: _creating ? null : () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: _creating ? null : submit,
                child: _creating
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Text('Add sensor'),
              ),
            ],
          );
        },
      ),
    );
    name.dispose();
    if (created == null) {
      if (mounted) await _refresh();
      return;
    }
    if (!mounted) return;
    await _refresh();
    if (!mounted) return;
    if (created.apiKey.isNotEmpty) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Sensor key — copy it now'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Device key for ${created.device.name}. This is the only time the full key is shown. '
                'Send readings with the X-Device-Key header.',
                style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.45, color: AppColors.muted),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.subtleFill,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(color: AppColors.line),
                ),
                child: SelectableText(
                  created.apiKey,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.45, color: AppColors.ink),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: created.apiKey));
                    if (dialogContext.mounted) {
                      showAppSnack(dialogContext, 'Sensor key copied.');
                    }
                  },
                  icon: const Icon(Icons.copy_outlined, size: 17),
                  label: const Text('Copy key'),
                ),
              ),
            ],
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('I have saved the key'),
            ),
          ],
        ),
      );
    } else {
      showAppSnack(
        context,
        'Sensor added, but the server did not return a device key. Create a new sensor to get a key.',
        error: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final farms = ref.watch(farmsProvider).valueOrNull ?? const <FarmRow>[];
    final devicesAsync = ref.watch(sensorDevicesProvider);
    final readingsAsync = ref.watch(sensorReadingsProvider(_farmId));
    final sync = ref.watch(syncControllerProvider);
    final lowData = ref.watch(lowDataModeProvider);
    final farmNames = {for (final f in farms) f.id: f.name};
    final validFarm = farms.any((f) => f.id == _farmId) ? _farmId : null;
    final devices = devicesAsync.valueOrNull ?? const <SensorDeviceRow>[];
    final visibleDevices = validFarm == null
        ? devices
        : devices.where((d) => d.farmId == validFarm).toList();

    return Scaffold(
      appBar: AgriAppBar(
        title: 'Farm sensors',
        actions: [
          IconButton(
            tooltip: 'Add sensor',
            icon: const Icon(Icons.add),
            onPressed: () => _addDevice(farms),
          ),
          IconButton(
            tooltip: 'Refresh sensors',
            icon: _loading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            onPressed: _loading ? null : () => _refresh(connect: true),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        children: [
          const Tag(label: 'Live updates need internet', icon: Icons.sensors_outlined),
          const SizedBox(height: 8),
          const Text(
            'Sensor readings are saved on this device as they arrive, so the latest values stay readable offline with their timestamps. '
            'Live streaming only runs while this screen is open.',
            style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.5, color: AppColors.muted),
          ),
          const SizedBox(height: 12),
          AppCard(
            padding: const EdgeInsets.all(12),
            color: AppColors.subtleFill,
            child: Row(
              children: [
                Icon(_statusIcon(_status, sync.isOnline), size: 20, color: _statusColor(_status, sync.isOnline)),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _statusLabel(_status, sync.isOnline),
                        style: TextStyle(
                          fontFamily: 'Inter',
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: _statusColor(_status, sync.isOnline),
                        ),
                      ),
                      if (_statusMessage != null)
                        Text(
                          _statusMessage!,
                          style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          if (lowData && sync.isOnline)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: InlineNotice(
                tone: NoticeTone.info,
                title: 'Low Data Mode',
                message: _status == IotRealtimeStatus.connected
                    ? 'The live stream is running because you started it on this screen. It stops when you leave this screen.'
                    : 'Live sensor streaming is paused to save data. Saved readings are still loaded when you refresh.',
                actionLabel: _status == IotRealtimeStatus.connected ? 'Pause live stream' : 'Start live stream',
                onAction: () {
                  if (_status == IotRealtimeStatus.connected) {
                    _repo.disconnectRealtime();
                    setState(() {});
                  } else {
                    unawaited(_repo.connectRealtime());
                    setState(() {});
                  }
                },
              ),
            ),
          if (farms.isNotEmpty)
            AppDropdown<String>(
              label: 'Filter by farm',
              value: validFarm,
              hint: 'All farms',
              items: [
                const DropdownMenuItem<String>(value: null, child: Text('All farms')),
                ...farms.map((f) => DropdownMenuItem(value: f.id, child: Text(f.name))),
              ],
              onChanged: (value) {
                if (_loading) return;
                setState(() {
                  _farmId = value;
                  _error = null;
                });
                final syncNow = ref.read(syncControllerProvider);
                if (syncNow.isOnline) {
                  _repo.refreshReadings(farmId: value).catchError((_) => 0);
                }
              },
            ),
          const SizedBox(height: 12),
          if (_error != null) ...[
            InlineNotice(tone: NoticeTone.error, title: 'Refresh did not finish', message: _error!),
            const SizedBox(height: 12),
          ],
          if (!sync.isOnline) ...[
            const InlineNotice(
              tone: NoticeTone.warning,
              title: 'You are offline',
              message: 'Showing cached sensor readings with their original timestamps. Live updates resume when you are online.',
            ),
            const SizedBox(height: 12),
          ],
          SectionHeader(
            title: 'Sensors (${visibleDevices.length})',
            actionLabel: 'Add sensor',
            onAction: () => _addDevice(farms),
          ),
          if (devicesAsync.isLoading && devices.isEmpty)
            const LoadingView(message: 'Loading sensors…')
          else if (visibleDevices.isEmpty)
            AppCard(
              color: AppColors.subtleFill,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'No sensors registered yet.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'Add a sensor here to get its one-time device key. Your sensor firmware then sends temperature, humidity, soil moisture, and light readings to the AgriConnect API.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.5, color: AppColors.muted),
                  ),
                  if (farms.isEmpty) ...[
                    const SizedBox(height: 8),
                    const Text(
                      'Add a farm in the Farms tab before registering a sensor.',
                      style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                    ),
                  ],
                ],
              ),
            )
          else
            ...visibleDevices.map(
              (device) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: AppCard(
                  padding: const EdgeInsets.all(13),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.sensors_outlined, color: AppColors.green, size: 21),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              device.name,
                              style: const TextStyle(fontFamily: 'Inter', fontSize: 14.5, fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              [
                                if (farmNames[device.farmId] != null) farmNames[device.farmId]!,
                                device.lastSeenAt == null
                                    ? 'No readings received yet'
                                    : 'Last reading ${formatRelative(device.lastSeenAt)}',
                              ].join(' · '),
                              style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          const SizedBox(height: 16),
          const SectionHeader(title: 'Latest readings'),
          readingsAsync.when(
            loading: () => const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: LoadingView(message: 'Loading readings…'),
            ),
            error: (e, _) => ErrorRetryView(
              message: 'Saved readings could not be opened.',
              onRetry: () => ref.invalidate(sensorReadingsProvider(_farmId)),
            ),
            data: (readings) {
              if (readings.isEmpty) {
                return const AppCard(
                  color: AppColors.subtleFill,
                  child: Text(
                    'No readings saved yet. Once a registered sensor sends data while you are online, its readings are cached here for offline viewing.',
                    style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.5, color: AppColors.muted),
                  ),
                );
              }
              return Column(
                children: readings
                    .take(30)
                    .map(
                      (reading) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _ReadingCard(
                          reading: reading,
                          farmName: farmNames[reading.farmId],
                        ),
                      ),
                    )
                    .toList(),
              );
            },
          ),
        ],
      ),
    );
  }

  static String _statusLabel(IotRealtimeStatus status, bool online) {
    if (!online) return 'Offline — live stream disconnected';
    switch (status) {
      case IotRealtimeStatus.connected:
        return 'Live stream connected';
      case IotRealtimeStatus.connecting:
        return 'Connecting live stream…';
      case IotRealtimeStatus.reconnecting:
        return 'Reconnecting live stream…';
      case IotRealtimeStatus.error:
        return 'Live stream unavailable';
      case IotRealtimeStatus.disconnected:
        return 'Live stream off';
    }
  }

  static IconData _statusIcon(IotRealtimeStatus status, bool online) {
    if (!online) return Icons.wifi_off_outlined;
    switch (status) {
      case IotRealtimeStatus.connected:
        return Icons.sensors;
      case IotRealtimeStatus.connecting:
      case IotRealtimeStatus.reconnecting:
        return Icons.sync;
      case IotRealtimeStatus.error:
        return Icons.error_outline;
      case IotRealtimeStatus.disconnected:
        return Icons.sensors_off_outlined;
    }
  }

  static Color _statusColor(IotRealtimeStatus status, bool online) {
    if (!online) return AppColors.muted;
    switch (status) {
      case IotRealtimeStatus.connected:
        return AppColors.green;
      case IotRealtimeStatus.connecting:
      case IotRealtimeStatus.reconnecting:
      case IotRealtimeStatus.disconnected:
        return AppColors.muted;
      case IotRealtimeStatus.error:
        return AppColors.red;
    }
  }
}

class _ReadingCard extends StatelessWidget {
  const _ReadingCard({required this.reading, this.farmName});

  final SensorReadingRow reading;
  final String? farmName;

  @override
  Widget build(BuildContext context) {
    final hasAny = reading.temperatureC != null ||
        reading.humidityPct != null ||
        reading.soilMoisturePct != null ||
        reading.lightLux != null;
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  reading.deviceName ?? 'Sensor',
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 14.5, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    formatDateTime(reading.recordedAt),
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, fontWeight: FontWeight.w600, color: AppColors.ink),
                  ),
                  if (farmName != null)
                    Text(
                      farmName!,
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 12, color: AppColors.muted),
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (!hasAny)
            const Text(
              'This reading did not include any sensor values.',
              style: TextStyle(fontFamily: 'Inter', fontSize: 13, color: AppColors.muted),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _ReadingMetric(label: 'Temp', value: _fmt(reading.temperatureC, '°C')),
                _ReadingMetric(label: 'Humidity', value: _fmt(reading.humidityPct, '%')),
                _ReadingMetric(label: 'Soil moisture', value: _fmt(reading.soilMoisturePct, '%')),
                _ReadingMetric(label: 'Light', value: _fmt(reading.lightLux, ' lx', decimals: 0)),
              ],
            ),
          const SizedBox(height: 6),
          Text(
            'Recorded ${formatRelative(reading.recordedAt)}',
            style: const TextStyle(fontFamily: 'Inter', fontSize: 11.5, color: AppColors.muted),
          ),
        ],
      ),
    );
  }

  static String _fmt(double? value, String unit, {int decimals = 1}) {
    if (value == null) return '—';
    final text = decimals == 0 ? value.round().toString() : value.toStringAsFixed(decimals);
    return '$text$unit';
  }
}

class _ReadingMetric extends StatelessWidget {
  const _ReadingMetric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: AppColors.subtleFill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontFamily: 'Inter', fontSize: 11, color: AppColors.muted)),
          Text(value, style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}
