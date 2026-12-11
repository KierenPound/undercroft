import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/estate_service.dart';
import '../services/photo_cache_service.dart';
import '../theme/app_palette.dart';
import 'print_view.dart';

class HomeDashboardView extends ConsumerWidget {
  const HomeDashboardView({super.key});

  /// Shown above the rest, and only to owners — the readiness summary is
  /// owner-facing. Tinted with the selected scheme's accent.
  static const List<_SectionItem> _sections = [
    _SectionItem(
      title: 'My Letter to You',
      icon: Icons.mail_outline,
      color: Color(0xFF8B5E3C),
    ),
    _SectionItem(
      title: 'What to Do First',
      icon: Icons.flag,
      color: Color(0xFFD64545),
    ),
    _SectionItem(
      title: 'Legal Documents',
      icon: Icons.description,
      color: Color(0xFF2D5FCD),
    ),
    _SectionItem(
      title: 'Who to Notify',
      icon: Icons.notifications,
      color: Color(0xFF3A8D5A),
      route: '/who-to-notify',
    ),
    _SectionItem(
      title: 'Running the House',
      icon: Icons.home,
      color: Color(0xFFE08A2C),
    ),
    _SectionItem(
      title: 'Funeral Arrangements',
      icon: Icons.nature,
      color: Color(0xFF7B3FB0),
    ),
    _SectionItem(
      title: 'Cars',
      icon: Icons.directions_car,
      color: Color(0xFF2B6E8F),
    ),
    _SectionItem(
      title: 'Confirmation',
      icon: Icons.verified,
      color: Color(0xFF2B8F6E),
    ),
    _SectionItem(
      title: 'My Songs',
      icon: Icons.music_note,
      color: Color(0xFFC44B8A),
      route: '/my-songs',
    ),
    _SectionItem(
      title: 'Ad Hoc Data',
      icon: Icons.inventory_2_outlined,
      color: Color(0xFF5B6BB5),
      route: '/ad-hoc-data',
    ),
    _SectionItem(
      title: 'IHT Modeller',
      icon: Icons.calculate_outlined,
      color: Color(0xFF8A6A2F),
      route: '/iht-planner',
    ),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final processRegion = ref.watch(estateProcessRegionProvider).valueOrNull ??
        EstateProcessRegion.scotland;
    final isOwner = ref.watch(isOwnerProvider).valueOrNull ?? false;

    final sections = [
      if (isOwner)
        _SectionItem(
          title: 'Readiness',
          icon: Icons.fact_check_outlined,
          color: AppPalette.of(context).accent,
        ),
      ..._sections,
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('UnderCroft'),
        backgroundColor: Theme.of(context).colorScheme.surface,
        surfaceTintColor: Colors.transparent,
        actions: [
          IconButton(
            icon: const Icon(Icons.print_outlined),
            tooltip: 'Print',
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const PrintView()),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Settings',
            onPressed: () => context.push('/settings'),
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            tooltip: 'Sign out',
            onPressed: () async {
              await clearEstatePhotoCache();
              await Supabase.instance.client.auth.signOut();
              if (context.mounted) context.go('/login');
            },
          ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: AppPalette.of(context).backgroundGradient,
        ),
        child: ListView.separated(
          padding: const EdgeInsets.all(16),
          itemCount: sections.length,
          separatorBuilder: (_, __) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final baseSection = sections[index];
            final section = baseSection.title == 'Confirmation' &&
                    processRegion == EstateProcessRegion.ewni
                ? baseSection.copyWith(displayTitle: 'Probate')
                : baseSection;
            return _SectionRow(section: section);
          },
        ),
      ),
    );
  }
}

class _SectionItem {
  final String title;
  final String displayTitle;
  final IconData icon;
  final Color color;
  final String? route;

  const _SectionItem({
    required this.title,
    String? displayTitle,
    required this.icon,
    required this.color,
    this.route,
  }) : displayTitle = displayTitle ?? title;

  _SectionItem copyWith({
    String? title,
    String? displayTitle,
    IconData? icon,
    Color? color,
    String? route,
  }) {
    return _SectionItem(
      title: title ?? this.title,
      displayTitle: displayTitle ?? this.displayTitle,
      icon: icon ?? this.icon,
      color: color ?? this.color,
      route: route ?? this.route,
    );
  }
}

class _SectionRow extends StatelessWidget {
  final _SectionItem section;

  const _SectionRow({required this.section});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppPalette.of(context).cardSurface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          if (section.route != null) {
            context.push(section.route!);
          } else {
            // Navigate via path parameter so the section survives a
            // browser refresh (go_router's `extra` is lost on reload).
            context.push('/section/${Uri.encodeComponent(section.title)}');
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: section.color.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(section.icon, color: section.color, size: 24),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  section.displayTitle,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
              Icon(
                Icons.chevron_right,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                size: 24,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
