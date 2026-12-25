import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../repositories/sections_repository.dart';
import '../services/estate_service.dart';
import '../services/photo_cache_service.dart';
import '../theme/app_palette.dart';
import 'ad_hoc_data_view.dart';
import 'home_dashboard_view.dart';
import 'iht_planner_view.dart';
import 'my_songs_view.dart';
import 'print_view.dart';
import 'section_detail_view.dart';
import 'who_to_notify_list_view.dart';

/// The desktop desk: a laptop/wide-screen web layout of the same app.
///
/// A fixed 260px rail picks the section; the right-hand pane shows it. Up to
/// [twoPaneMinWidth] there is one fixed-width centred column, and from there
/// two side-by-side panes, each scrolling on its own. The rail loads into
/// whichever pane has focus. Narrow windows fall back to the phone dashboard
/// (see [RootHome]), so a phone held upright is unchanged.
///
/// Ownership of the layout is here; the sections themselves render through
/// their `embedded` form so they mount without their own Scaffold/AppBar.
class DeskView extends ConsumerStatefulWidget {
  const DeskView({super.key});

  /// Rail width, fixed at every desk size.
  static const double railWidth = 260;

  /// Below this window width the phone dashboard is used instead — there is
  /// not enough room for the rail plus a usable column. 820 leaves the
  /// narrowest desk a 560 pt column beside the fixed rail, and is low enough
  /// for the iPhone Duo's inner display unfolded and sideways, which Safari
  /// reports as about 890 pt wide. A phone upright is 430 pt at most.
  static const double minWidth = 820;

  /// A width on its own would let a phone lying sideways qualify — a Pro Max
  /// is about 956 x 430 — so the desk also needs a screen with a real short
  /// side. The Duo's inner display is left roughly 570 pt tall in landscape
  /// once Safari's chrome is gone, every iPad is 600 pt or more, and no phone
  /// reaches 500 even turned sideways.
  static const double minShortestSide = 520;

  /// The single centred column, laptop-sized.
  static const double singleColumnWidth = 900;

  /// Each pane on a very wide screen.
  static const double paneWidth = 820;

  /// From this window width the content splits into two panes.
  static const double twoPaneMinWidth = 1900;

  /// The two sections the desk opens on.
  static const List<String> _initialPanes = [
    'What to Do First',
    'Who to Notify',
  ];

  @override
  ConsumerState<DeskView> createState() => _DeskViewState();
}

class _DeskSection {
  final String title;
  final IconData icon;
  final Color color;

  const _DeskSection({
    required this.title,
    required this.icon,
    required this.color,
  });
}

class _DeskViewState extends ConsumerState<DeskView> {
  /// All rail entries, in dashboard order. Readiness is prepended for owners.
  static const List<_DeskSection> _sections = [
    _DeskSection(
      title: 'My Letter to You',
      icon: Icons.mail_outline,
      color: Color(0xFF8B5E3C),
    ),
    _DeskSection(
      title: 'What to Do First',
      icon: Icons.flag,
      color: Color(0xFFD64545),
    ),
    _DeskSection(
      title: 'Legal Documents',
      icon: Icons.description,
      color: Color(0xFF2D5FCD),
    ),
    _DeskSection(
      title: 'Who to Notify',
      icon: Icons.notifications,
      color: Color(0xFF3A8D5A),
    ),
    _DeskSection(
      title: 'Running the House',
      icon: Icons.home,
      color: Color(0xFFE08A2C),
    ),
    _DeskSection(
      title: 'Funeral Arrangements',
      icon: Icons.nature,
      color: Color(0xFF7B3FB0),
    ),
    _DeskSection(
      title: 'Cars',
      icon: Icons.directions_car,
      color: Color(0xFF2B6E8F),
    ),
    _DeskSection(
      title: 'Confirmation',
      icon: Icons.verified,
      color: Color(0xFF2B8F6E),
    ),
    _DeskSection(
      title: 'My Songs',
      icon: Icons.music_note,
      color: Color(0xFFC44B8A),
    ),
    _DeskSection(
      title: 'Ad Hoc Data',
      icon: Icons.inventory_2_outlined,
      color: Color(0xFF5B6BB5),
    ),
    _DeskSection(
      title: 'IHT Modeller',
      icon: Icons.calculate_outlined,
      color: Color(0xFF8A6A2F),
    ),
  ];

  /// The section shown in each pane, by canonical title. Pane 1 only exists on
  /// screens wide enough to show it.
  late final List<String> _paneTitles =
      List<String>.of(DeskView._initialPanes);

  /// Which pane the rail loads into (0 or 1).
  int _focused = 0;

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final isOwner = ref.watch(isOwnerProvider).valueOrNull ?? false;
    final processRegion = ref.watch(estateProcessRegionProvider).valueOrNull ??
        EstateProcessRegion.scotland;

    final readySection = _DeskSection(
      title: 'Readiness',
      icon: Icons.fact_check_outlined,
      color: palette.accent,
    );
    final sections = [
      if (isOwner) readySection,
      ..._sections,
    ];

    // The rail highlights whichever sections are currently in a pane.
    final activeTitles = _paneTitles.toSet();

    return Scaffold(
      backgroundColor: palette.backgroundTop,
      // On an iPad or an unfolded Duo the desk runs under the status bar and
      // the Dynamic Island, so the whole desk is inset; on the web the insets
      // are zero and this does nothing.
      body: SafeArea(
        child: Column(
          children: [
            _TopStrip(palette: palette),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final twoPane =
                      constraints.maxWidth >= DeskView.twoPaneMinWidth;
                  // A window narrowing from two panes to one must not leave the
                  // rail loading into a pane that is no longer on screen.
                  final focused = twoPane ? _focused : 0;

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Rail(
                        sections: sections,
                        activeTitles: activeTitles,
                        processRegion: processRegion,
                        palette: palette,
                        onSelect: (title) => _loadInto(focused, title),
                      ),
                      Expanded(
                        child: _contentArea(
                          constraints.maxWidth - DeskView.railWidth,
                          twoPane: twoPane,
                          focused: focused,
                          sections: sections,
                          processRegion: processRegion,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _loadInto(int pane, String title) {
    if (_paneTitles[pane] == title) return;
    setState(() => _paneTitles[pane] = title);
  }

  Widget _contentArea(
    double available, {
    required bool twoPane,
    required int focused,
    required List<_DeskSection> sections,
    required EstateProcessRegion processRegion,
  }) {
    const pad = 20.0;
    const gap = 20.0;

    if (!twoPane) {
      final width = math.min(DeskView.singleColumnWidth, available - pad * 2);
      return Padding(
        padding: const EdgeInsets.all(pad),
        child: Center(
          child: SizedBox(
            width: width,
            height: double.infinity,
            child: _pane(0, focused, sections, processRegion),
          ),
        ),
      );
    }

    final width = math.min(DeskView.paneWidth, (available - pad * 2 - gap) / 2);
    return Padding(
      padding: const EdgeInsets.all(pad),
      child: Center(
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: width,
              height: double.infinity,
              child: _pane(0, focused, sections, processRegion),
            ),
            const SizedBox(width: gap),
            SizedBox(
              width: width,
              height: double.infinity,
              child: _pane(1, focused, sections, processRegion),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pane(
    int index,
    int focused,
    List<_DeskSection> sections,
    EstateProcessRegion processRegion,
  ) {
    final title = _paneTitles[index];
    final section = sections.firstWhere(
      (s) => s.title == title,
      orElse: () => _DeskSection(
        title: title,
        icon: Icons.folder_outlined,
        color: AppPalette.of(context).accent,
      ),
    );
    final displayTitle = title == 'Confirmation' &&
            processRegion == EstateProcessRegion.ewni
        ? 'Probate'
        : title;

    return _DeskPane(
      title: displayTitle,
      icon: section.icon,
      accent: section.color,
      focused: index == focused,
      onActivate: () => setState(() => _focused = index),
      child: KeyedSubtree(
        key: ValueKey('desk-pane-$index-$title'),
        child: _buildSection(title),
      ),
    );
  }

  Widget _buildSection(String title) {
    switch (title) {
      case 'Who to Notify':
        return const WhoToNotifyListView(embedded: true);
      case 'My Songs':
        return const MySongsView(embedded: true);
      case 'Ad Hoc Data':
        return const AdHocDataView(embedded: true);
      case 'IHT Modeller':
        return const IhtPlannerView(embedded: true);
      default:
        final config = sectionConfigByTitle(title);
        if (config == null) return const SizedBox.shrink();
        return SectionDetailView(config: config, embedded: true);
    }
  }
}

/// One pane: a framed, independently-scrolling column with its section header.
class _DeskPane extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color accent;
  final bool focused;
  final VoidCallback onActivate;
  final Widget child;

  const _DeskPane({
    required this.title,
    required this.icon,
    required this.accent,
    required this.focused,
    required this.onActivate,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onActivate,
      behavior: HitTestBehavior.translucent,
      // The coloured edge and the focus pill together are the focus feedback:
      // a 2px tinted border plus a pill in the header for the focused pane.
      child: Container(
        decoration: BoxDecoration(
          color: AppPalette.of(context).cardSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: focused
                ? accent
                : Theme.of(context).colorScheme.outlineVariant,
            width: focused ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            _PaneHeader(
              title: title,
              icon: icon,
              accent: accent,
              focused: focused,
            ),
            Divider(
              height: 1,
              thickness: 1,
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

class _PaneHeader extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color accent;
  final bool focused;

  const _PaneHeader({
    required this.title,
    required this.icon,
    required this.accent,
    required this.focused,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Row(
        children: [
          Icon(icon, size: 18, color: accent),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
          if (focused)
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Text(
                'Focused',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The persistent left rail. Labels stay on one line; each keeps its section
/// colour as a letter badge.
class _Rail extends StatelessWidget {
  final List<_DeskSection> sections;
  final Set<String> activeTitles;
  final EstateProcessRegion processRegion;
  final AppPalette palette;
  final ValueChanged<String> onSelect;

  const _Rail({
    required this.sections,
    required this.activeTitles,
    required this.processRegion,
    required this.palette,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: DeskView.railWidth,
      decoration: BoxDecoration(
        color: palette.cardSurface,
        border: Border(
          right: BorderSide(
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        ),
      ),
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          for (final section in sections)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _RailRow(
                section: section,
                displayTitle: section.title == 'Confirmation' &&
                        processRegion == EstateProcessRegion.ewni
                    ? 'Probate'
                    : section.title,
                active: activeTitles.contains(section.title),
                onTap: () => onSelect(section.title),
              ),
            ),
        ],
      ),
    );
  }
}

class _RailRow extends StatelessWidget {
  final _DeskSection section;
  final String displayTitle;
  final bool active;
  final VoidCallback onTap;

  const _RailRow({
    required this.section,
    required this.displayTitle,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: active ? section.color.withValues(alpha: 0.12) : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: section.color.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Center(
                  child: Text(
                    displayTitle.isEmpty ? '?' : displayTitle[0],
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: section.color,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? section.color : scheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The desk's top strip: the mark on the left, the desk-wide actions on the
/// right. Print prints the whole estate, as it does on the dashboard.
class _TopStrip extends StatelessWidget {
  final AppPalette palette;

  const _TopStrip({required this.palette});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: palette.cardSurface,
        border: Border(
          bottom: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      child: Row(
        children: [
          Image.asset(
            'assets/icon/gravestone_mark.png',
            width: 26,
            height: 26,
          ),
          const SizedBox(width: 10),
          Text(
            'UnderCroft',
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: scheme.onSurface,
            ),
          ),
          const Spacer(),
          _TopAction(
            icon: Icons.print_outlined,
            label: 'Print',
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const PrintView()),
            ),
          ),
          const SizedBox(width: 6),
          _TopAction(
            icon: Icons.settings_outlined,
            label: 'Settings',
            onTap: () => context.push('/settings'),
          ),
          const SizedBox(width: 6),
          _TopAction(
            icon: Icons.logout,
            label: 'Sign out',
            onTap: () async {
              await clearEstatePhotoCache();
              await Supabase.instance.client.auth.signOut();
              if (context.mounted) context.go('/login');
            },
          ),
        ],
      ),
    );
  }
}

class _TopAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _TopAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 20),
      label: Text(label),
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.onSurface,
      ),
    );
  }
}

/// The wide entry point, web and native. A window with room for the rail gets
/// the desk; everything smaller — a phone held upright, a narrow browser
/// window, the Duo's outer display — keeps the existing dashboard, so the
/// phone layout is unchanged.
class RootHome extends StatelessWidget {
  const RootHome({super.key});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < DeskView.minWidth ||
            math.min(constraints.maxWidth, constraints.maxHeight) <
                DeskView.minShortestSide) {
          return const HomeDashboardView();
        }
        return const DeskView();
      },
    );
  }
}
