import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/common.dart';
import '../../../data/local/app_database.dart';
import '../../../providers.dart';

class DiseaseLibraryScreen extends ConsumerStatefulWidget {
  const DiseaseLibraryScreen({super.key});

  @override
  ConsumerState<DiseaseLibraryScreen> createState() => _DiseaseLibraryScreenState();
}

class _DiseaseLibraryScreenState extends ConsumerState<DiseaseLibraryScreen> {
  final _search = TextEditingController();
  String? _crop;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(diseaseReferencesProvider);
    final query = _search.text.trim().toLowerCase();
    return Scaffold(
      appBar: const AgriAppBar(title: 'Disease references'),
      body: async.when(
        loading: () => const LoadingView(message: 'Loading references…'),
        error: (e, _) => ErrorRetryView(
          message: 'Disease references could not be opened.',
          onRetry: () => ref.invalidate(diseaseReferencesProvider),
        ),
        data: (all) {
          final crops = all.map((r) => r.crop).toSet().toList()..sort();
          final validCrop = crops.contains(_crop) ? _crop : null;
          final filtered = all.where((r) {
            if (validCrop != null && r.crop != validCrop) return false;
            if (query.isEmpty) return true;
            return r.diseaseName.toLowerCase().contains(query) ||
                r.crop.toLowerCase().contains(query) ||
                r.summary.toLowerCase().contains(query);
          }).toList();
          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Column(
                  children: [
                    TextField(
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        labelText: 'Search diseases and crops',
                        prefixIcon: const Icon(Icons.search, size: 20),
                        suffixIcon: _search.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Clear search',
                                icon: const Icon(Icons.close, size: 18),
                                onPressed: () {
                                  _search.clear();
                                  setState(() {});
                                },
                              ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    AppDropdown<String>(
                      label: 'Filter by crop',
                      value: validCrop,
                      hint: 'All crops',
                      items: [
                        const DropdownMenuItem<String>(value: null, child: Text('All crops')),
                        ...crops.map((c) => DropdownMenuItem(value: c, child: Text(c))),
                      ],
                      onChanged: (v) => setState(() => _crop = v),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '${filtered.length} of ${all.length} reference${all.length == 1 ? '' : 's'} · available offline',
                        style: const TextStyle(fontFamily: 'Inter', fontSize: 12.5, color: AppColors.muted),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: all.isEmpty
                    ? const EmptyState(
                        icon: Icons.menu_book_outlined,
                        title: 'No references available',
                        message: 'Disease reference entries ship with the app and load when you first open it.',
                      )
                    : filtered.isEmpty
                        ? EmptyState(
                            icon: Icons.search_off,
                            title: 'No matching references',
                            message: 'Try a different crop or search word.',
                            actionLabel: 'Clear filters',
                            onAction: () {
                              _search.clear();
                              setState(() => _crop = null);
                            },
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
                            itemCount: filtered.length,
                            separatorBuilder: (_, _) => const SizedBox(height: 8),
                            itemBuilder: (context, index) {
                              final ref = filtered[index];
                              return AppCard(
                                padding: EdgeInsets.zero,
                                child: ListTile(
                                  leading: Icon(
                                    ref.healthy ? Icons.verified_outlined : Icons.coronavirus_outlined,
                                    color: ref.healthy ? AppColors.green : AppColors.amber,
                                  ),
                                  title: Text(ref.diseaseName),
                                  subtitle: Text(ref.crop),
                                  trailing: Tag(
                                    label: ref.healthy ? 'Healthy' : 'Disease',
                                    color: ref.healthy ? AppColors.green : AppColors.amber,
                                    background: ref.healthy ? AppColors.greenTint : AppColors.amberTint,
                                  ),
                                  onTap: () => Navigator.of(context).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => DiseaseReferenceDetailScreen(referenceKey: ref.key),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class DiseaseReferenceDetailScreen extends ConsumerWidget {
  const DiseaseReferenceDetailScreen({super.key, required this.referenceKey});

  final String referenceKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: const AgriAppBar(title: 'Disease guide'),
      body: FutureBuilder<DiseaseReferenceRow?>(
        future: ref.read(contentRepositoryProvider).getDiseaseReference(referenceKey),
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const LoadingView(message: 'Opening reference…');
          }
          final item = snapshot.data;
          if (item == null) {
            return const EmptyState(
              icon: Icons.menu_book_outlined,
              title: 'Reference not found',
              message: 'This scan has no matching offline reference entry.',
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  Tag(label: item.crop, color: AppColors.green, background: AppColors.greenTint),
                  Tag(
                    label: item.healthy ? 'Healthy leaf' : 'Disease',
                    color: item.healthy ? AppColors.green : AppColors.amber,
                    background: item.healthy ? AppColors.greenTint : AppColors.amberTint,
                  ),
                  const Tag(label: 'Offline reference', icon: Icons.offline_pin_outlined),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                item.diseaseName,
                style: const TextStyle(fontFamily: 'Inter', fontSize: 23, fontWeight: FontWeight.w700, height: 1.25),
              ),
              const SizedBox(height: 10),
              Text(
                item.summary,
                style: const TextStyle(fontFamily: 'Inter', fontSize: 14.5, height: 1.55),
              ),
              const SizedBox(height: 18),
              _BulletSection(
                title: item.healthy ? 'What was checked' : 'Symptoms to look for',
                icon: Icons.search_outlined,
                items: _decodeList(item.symptoms),
              ),
              const SizedBox(height: 12),
              _BulletSection(
                title: item.healthy ? 'Keep monitoring' : 'What you can do',
                icon: Icons.healing_outlined,
                items: _decodeList(item.management),
              ),
              const SizedBox(height: 12),
              _BulletSection(
                title: 'Prevention',
                icon: Icons.shield_outlined,
                items: _decodeList(item.prevention),
              ),
              const SizedBox(height: 16),
              const InlineNotice(
                tone: NoticeTone.info,
                message: 'General guidance only. For pesticide or fungicide use, confirm the problem locally, '
                    'use only products registered for that crop, and follow the label and pre-harvest interval.',
              ),
            ],
          );
        },
      ),
    );
  }
}

List<String> _decodeList(String raw) {
  try {
    return (jsonDecode(raw) as List<dynamic>).map((e) => e.toString()).toList();
  } catch (_) {
    return const [];
  }
}

class _BulletSection extends StatelessWidget {
  const _BulletSection({required this.title, required this.icon, required this.items});

  final String title;
  final IconData icon;
  final List<String> items;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: AppColors.green),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontFamily: 'Inter', fontSize: 15.5, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...items.map(
            (item) => Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 7),
                    child: SizedBox(
                      width: 5,
                      height: 5,
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: AppColors.green, shape: BoxShape.circle),
                      ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      item,
                      style: const TextStyle(fontFamily: 'Inter', fontSize: 14, height: 1.5),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
