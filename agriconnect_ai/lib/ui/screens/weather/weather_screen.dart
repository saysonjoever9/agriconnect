import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatting.dart';
import '../../../core/validation.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../data/repositories/weather_repository.dart';
import '../../../providers.dart';

class WeatherScreen extends ConsumerStatefulWidget {
  const WeatherScreen({super.key});

  @override
  ConsumerState<WeatherScreen> createState() => _WeatherScreenState();
}

class _WeatherScreenState extends ConsumerState<WeatherScreen> {
  final _lat = TextEditingController();
  final _lon = TextEditingController();
  String? _farmId;
  bool _loading = false;
  bool _bootstrapped = false;
  String? _formError;
  String? _error;
  WeatherResult? _result;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _bootstrap());
  }

  @override
  void dispose() {
    _lat.dispose();
    _lon.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    final repo = ref.read(weatherRepositoryProvider);
    try {
      final latest = await repo.latest();
      final farms = await ref.read(farmRepositoryProvider).getFarms();
      FarmRow? withCoords;
      for (final farm in farms) {
        if (farm.latitude != null && farm.longitude != null) {
          withCoords = farm;
          break;
        }
      }
      if (!mounted) return;
      if (withCoords != null) {
        setState(() {
          _farmId = withCoords!.id;
          _lat.text = withCoords.latitude!.toStringAsFixed(4);
          _lon.text = withCoords.longitude!.toStringAsFixed(4);
          _bootstrapped = true;
        });
        await _load();
        return;
      }
      if (latest != null) {
        setState(() {
          _lat.text = latest.latitude.toStringAsFixed(4);
          _lon.text = latest.longitude.toStringAsFixed(4);
          _result = WeatherResult(
            data: WeatherRepository.decode(latest),
            fetchedAt: latest.fetchedAt,
            fromCache: true,
            stale: latest.stale,
          );
          _bootstrapped = true;
        });
        // Refresh quietly when the service is reachable; otherwise cached data
        // remains on screen.
        if (ref.read(syncControllerProvider).isOnline) {
          await _load(quiet: true);
        }
        return;
      }
      setState(() => _bootstrapped = true);
    } catch (_) {
      if (mounted) setState(() => _bootstrapped = true);
    }
  }

  Future<void> _load({bool force = false, bool quiet = false}) async {
    if (_loading) return;
    final latError = validateRequired(_lat.text, label: 'Latitude');
    final lonError = validateRequired(_lon.text, label: 'Longitude');
    final lat = double.tryParse(_lat.text.trim());
    final lon = double.tryParse(_lon.text.trim());
    String? formError;
    if (latError != null || lonError != null) {
      formError = 'Enter both latitude and longitude.';
    } else if (lat == null || lon == null || lat < -90 || lat > 90 || lon < -180 || lon > 180) {
      formError = 'Use a valid latitude (-90 to 90) and longitude (-180 to 180).';
    }
    if (formError != null) {
      setState(() => _formError = formError);
      return;
    }
    setState(() {
      _formError = null;
      _error = null;
      _loading = true;
    });
    final lowData = ref.read(lowDataModeProvider);
    try {
      final result = await ref.read(weatherRepositoryProvider).fetchWeather(
            latitude: lat!,
            longitude: lon!,
            days: lowData ? 3 : 7,
            lowData: lowData,
            forceRefresh: force,
          );
      if (!mounted) return;
      setState(() {
        _result = result;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _result = null;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _result = null;
        _error = 'Weather could not be loaded right now. Check your connection and try again.';
      });
    }
  }

  void _selectFarm(String? farmId, List<FarmRow> farms) {
    FarmRow? farm;
    for (final f in farms) {
      if (f.id == farmId) farm = f;
    }
    if (farm == null) {
      setState(() => _farmId = null);
      return;
    }
    if (farm.latitude == null || farm.longitude == null) {
      showAppSnack(
        context,
        '${farm.name} has no coordinates yet. Edit the farm to add latitude and longitude, or enter them below.',
      );
      return;
    }
    setState(() {
      _farmId = farm!.id;
      _lat.text = farm.latitude!.toStringAsFixed(4);
      _lon.text = farm.longitude!.toStringAsFixed(4);
      _formError = null;
    });
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final farms = ref.watch(farmsProvider).valueOrNull ?? const <FarmRow>[];
    final sync = ref.watch(syncControllerProvider);
    final lowData = ref.watch(lowDataModeProvider);
    final validFarm = farms.any((f) => f.id == _farmId) ? _farmId : null;
    final result = _result;
    final data = result?.data;
    final current = (data?['current'] as Map?)?.cast<String, dynamic>();
    final dailyRaw = data?['daily'];
    final daily = dailyRaw is List ? dailyRaw.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList() : const <Map<String, dynamic>>[];

    return Scaffold(
      appBar: AgriAppBar(
        title: 'Weather',
        actions: [
          IconButton(
            tooltip: 'Refresh forecast',
            icon: _loading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh),
            onPressed: _loading ? null : () => _load(force: true),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        children: [
          Row(
            children: [
              const Tag(label: 'Internet required to update', icon: Icons.cloud_outlined),
              const SizedBox(width: 6),
              if (lowData) const Tag(label: 'Low Data: 3-day forecast'),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'Forecasts come from Open-Meteo through AgriConnect and are saved on this device with the time they were last updated, '
            'so the latest forecast stays readable offline.',
            style: TextStyle(fontFamily: 'Inter', fontSize: 13, height: 1.5, color: AppColors.muted),
          ),
          const SizedBox(height: 14),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppDropdown<String>(
                  label: 'Use a farm’s location',
                  value: validFarm,
                  hint: farms.isEmpty ? 'No farms yet' : 'Choose a farm (optional)',
                  enabled: farms.isNotEmpty,
                  items: [
                    ...farms.map(
                      (f) => DropdownMenuItem(
                        value: f.id,
                        child: Text(
                          f.latitude != null && f.longitude != null
                              ? f.name
                              : '${f.name} (no coordinates)',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ],
                  onChanged: (value) => _selectFarm(value, farms),
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: AppTextField(
                        controller: _lat,
                        label: 'Latitude',
                        hint: 'e.g. 14.1699',
                        keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                        textInputAction: TextInputAction.next,
                        onChanged: (_) => setState(() => _formError = null),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: AppTextField(
                        controller: _lon,
                        label: 'Longitude',
                        hint: 'e.g. 121.2441',
                        keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                        textInputAction: TextInputAction.done,
                        onFieldSubmitted: (_) => _load(),
                        onChanged: (_) => setState(() => _formError = null),
                      ),
                    ),
                  ],
                ),
                if (_formError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _formError!,
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.red),
                    ),
                  ),
                if (farms.isNotEmpty && !farms.any((f) => f.latitude != null && f.longitude != null))
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      'None of your farms have coordinates yet. Add them when editing a farm, or enter latitude and longitude here.',
                      style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.4, color: AppColors.muted),
                    ),
                  ),
                const SizedBox(height: 12),
                PrimaryButton(
                  label: result == null ? 'Get forecast' : 'Update forecast',
                  icon: Icons.wb_cloudy_outlined,
                  loading: _loading,
                  onPressed: _load,
                ),
                if (!sync.isOnline)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      'You are offline. Updating needs internet; any saved forecast for these coordinates stays available.',
                      style: TextStyle(fontFamily: 'Inter', fontSize: 12.5, height: 1.45, color: AppColors.muted),
                    ),
                  ),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 14),
            InlineNotice(
              tone: NoticeTone.error,
              title: 'Weather could not be loaded',
              message: _error!,
            ),
          ],
          if (!_bootstrapped) ...[
            const SizedBox(height: 20),
            const LoadingView(message: 'Loading saved weather…'),
          ] else if (result == null && _error == null && !_loading) ...[
            const SizedBox(height: 14),
            const AppCard(
              color: AppColors.subtleFill,
              child: Text(
                'No forecast on screen yet. Choose a farm with coordinates or enter a latitude and longitude, then tap Get forecast. '
                'The first forecast needs internet; after that, the latest one is kept for offline reading.',
                style: TextStyle(fontFamily: 'Inter', fontSize: 13.5, height: 1.5, color: AppColors.muted),
              ),
            ),
          ],
          if (result != null && data != null) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Tag(
                  label: result.stale
                      ? 'Saved forecast — may be out of date'
                      : (result.fromCache ? 'Cached forecast' : 'Updated forecast'),
                  color: result.stale ? AppColors.amber : AppColors.green,
                  background: result.stale ? AppColors.amberTint : AppColors.greenTint,
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              lastUpdatedLabel(result.fetchedAt),
              style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
            ),
            if (result.stale || result.note != null) ...[
              const SizedBox(height: 10),
              InlineNotice(
                tone: result.stale ? NoticeTone.warning : NoticeTone.info,
                title: result.stale ? 'Showing the last saved forecast' : 'Weather note',
                message: result.note ??
                    'This forecast was saved earlier and may no longer reflect current conditions. Update when you have internet.',
              ),
            ],
            const SizedBox(height: 12),
            if (current != null)
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      current['condition'] as String? ?? 'Current conditions',
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _temp(current['temperature_c']),
                      style: const TextStyle(
                        fontFamily: 'Inter',
                        fontSize: 38,
                        fontWeight: FontWeight.w700,
                        height: 1.1,
                        color: AppColors.ink,
                      ),
                    ),
                    if (current['time'] != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          'Observed ${formatDateTime(parseWeatherTime(current['time']))}',
                          style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                        ),
                      ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        _Metric(icon: Icons.water_drop_outlined, label: 'Humidity', value: _unit(current['humidity_pct'], '%')),
                        _Metric(icon: Icons.air, label: 'Wind', value: _unit(current['wind_speed_kmh'], 'km/h')),
                        _Metric(
                          icon: Icons.umbrella_outlined,
                          label: 'Rain now',
                          value: _unit(current['rain_mm'] ?? current['precipitation_mm'], 'mm'),
                        ),
                        _Metric(
                          icon: Icons.nights_stay_outlined,
                          label: 'Daylight',
                          value: current['is_day'] == true ? 'Day' : (current['is_day'] == false ? 'Night' : '—'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            if (daily.isNotEmpty) ...[
              const SizedBox(height: 18),
              SectionHeader(title: '${daily.length}-day forecast'),
              AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                child: Column(
                  children: [
                    for (var i = 0; i < daily.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 92,
                              child: Text(
                                dayLabel(daily[i]['date']?.toString()),
                                style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, fontWeight: FontWeight.w600),
                              ),
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    daily[i]['condition'] as String? ?? '—',
                                    style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Rain ${_unit(daily[i]['precipitation_probability_pct'], '%')} · ${_unit(daily[i]['precipitation_mm'], 'mm')}',
                                    style: const TextStyle(fontFamily: 'Inter', fontSize: 12, color: AppColors.muted),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${_shortTemp(daily[i]['temp_max_c'])} / ${_shortTemp(daily[i]['temp_min_c'])}',
                              style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.cloud_outlined, size: 16, color: AppColors.muted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    data['attribution'] as String? ?? 'Weather data by Open-Meteo (CC BY 4.0)',
                    style: const TextStyle(fontFamily: 'Inter', fontSize: 12, height: 1.45, color: AppColors.muted),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  static String _unit(dynamic value, String unit) {
    if (value is num) {
      final text = value == value.roundToDouble() ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
      return '$text$unit';
    }
    return '—';
  }

  static String _temp(dynamic value) => value is num ? '${value.round()}°C' : '—';

  static String _shortTemp(dynamic value) => value is num ? '${value.round()}°' : '—';
}

DateTime? parseWeatherTime(dynamic value) {
  if (value == null) return null;
  return DateTime.tryParse(value.toString());
}

class _Metric extends StatelessWidget {
  const _Metric({required this.icon, required this.label, required this.value});

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 130),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.subtleFill,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: AppColors.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17, color: AppColors.green),
          const SizedBox(width: 7),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontFamily: 'Inter', fontSize: 11.5, color: AppColors.muted)),
              Text(value, style: const TextStyle(fontFamily: 'Inter', fontSize: 13.5, fontWeight: FontWeight.w600)),
            ],
          ),
        ],
      ),
    );
  }
}
