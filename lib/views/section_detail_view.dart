import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../repositories/sections_repository.dart';
import '../services/estate_service.dart';
import '../theme/app_palette.dart';
import 'my_letter_view.dart';
import 'widgets/attachments_section.dart';
import 'widgets/cars_dashboard.dart';
import 'widgets/checklist_section.dart';
import 'widgets/confirmation_dashboard.dart';
import 'widgets/funeral_arrangements_dashboard.dart';
import 'widgets/legal_documents_dashboard.dart';
import 'widgets/notes_section.dart';
import 'widgets/photo_section.dart';
import 'widgets/readiness_dashboard.dart';
import 'widgets/running_the_houses_dashboard.dart';
import 'widgets/song_for_the_page_section.dart';
import 'widgets/what_to_do_first_dashboard.dart';

class SectionDetailView extends ConsumerWidget {
  final SectionConfig config;

  /// When true the page renders without its own [Scaffold]/[AppBar], so the
  /// desktop desk can mount it inside a pane. Phone and pushed-route use keeps
  /// the default `false` and is unchanged.
  final bool embedded;

  const SectionDetailView({
    super.key,
    required this.config,
    this.embedded = false,
  });

  Widget _jurisdictionNotice(EstateProcessRegion processRegion) {
    final text = processRegion == EstateProcessRegion.ewni
        ? 'You are currently viewing the England & Wales process. You can switch to Scotland in Settings.'
        : 'You are currently viewing the Scotland process. You can switch to England & Wales in Settings.';

    return Text(
      text,
      style: const TextStyle(
        color: Color(0xFF3A8D5A),
      ),
    );
  }

  static const String _disclaimerText =
      'UnderCroft helps you organise information and provides general '
      'guidance for your executors. It does not replace a legally valid '
      'will or professional legal, tax or financial advice.';

  /// A small underlined link that reads as tappable, rather than a button that
  /// competes with the page content.
  Widget _disclaimerLink(BuildContext context) {
    return TextButton.icon(
      onPressed: () => showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Disclaimer'),
          content: const Text(
            _disclaimerText,
            textAlign: TextAlign.justify,
            style: TextStyle(fontSize: 14, height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
      icon: const Icon(Icons.info_outline, size: 18),
      label: const Text('Disclaimer'),
      style: TextButton.styleFrom(
        foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(
          fontSize: 15,
          decoration: TextDecoration.underline,
        ),
      ),
    );
  }

  /// Wraps a loading/error/empty placeholder in a bare [Scaffold] for the
  /// pushed-route case, or returns it untouched when embedded in a desk pane.
  Widget _stateFrame(Widget child) =>
      embedded ? child : Scaffold(body: child);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncEstateId = ref.watch(estateIdProvider);
    final asyncIsOwner = ref.watch(isOwnerProvider);
    final processRegion = ref.watch(estateProcessRegionProvider).valueOrNull ??
        EstateProcessRegion.scotland;
    final isProbatePage = config.title == 'Confirmation' &&
        processRegion == EstateProcessRegion.ewni;
    final displayTitle = isProbatePage ? 'Probate' : config.title;

    return asyncEstateId.when(
      loading: () =>
          _stateFrame(const Center(child: CircularProgressIndicator())),
      error: (error, _) => _stateFrame(Center(child: Text('Error: $error'))),
      data: (estateId) {
        if (estateId.isEmpty) {
          return _stateFrame(const Center(child: Text('No estate found.')));
        }

        final isOwner = asyncIsOwner.valueOrNull ?? true;

        // "My Letter to You" is a standalone page: just the letter, with no
        // checklist, notes or attachments sections below it.
        if (config.title == 'My Letter to You') {
          return MyLetterView(config: config, embedded: embedded);
        }

        final asyncSection = ref.watch(sectionByTitleProvider(config));

        final body = Container(
          decoration: BoxDecoration(
            gradient: AppPalette.of(context).backgroundGradient,
          ),
          child: asyncSection.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(child: Text('Error: $error')),
              data: (section) {
                // Readiness is its own focused page: the status banner plus a
                // song, with none of the checklist/notes/attachment sections
                // that a normal content page carries. Owners only.
                if (section.title == 'Readiness') {
                  if (!isOwner) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'This page is for the estate owner.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 15, color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                      ),
                    );
                  }
                  return ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      const ReadinessDashboard(),
                      const SizedBox(height: 28),
                      SongForThePageSection(
                        youtubeUrl: section.youtubeUrl,
                        sectionId: section.id,
                        isOwner: isOwner,
                      ),
                      const SizedBox(height: 32),
                    ],
                  );
                }

                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (section.title == 'What to Do First')
                      WhatToDoFirstDashboard(
                        sectionId: section.id,
                        estateId: estateId,
                        isOwner: isOwner,
                        youtubeUrl: section.youtubeUrl,
                      )
                    else if (section.title == 'Legal Documents') ...[
                      PhotoSection(
                        sectionId: section.id,
                        estateId: estateId,
                        isOwner: isOwner,
                        defaultAsset:
                            'assets/images/defaults/default_legal_documents.jpeg',
                        sectionTitle: section.title,
                      ),
                      const SizedBox(height: 28),
                      LegalDocumentsDashboard(
                        sectionId: section.id,
                        estateId: estateId,
                        isOwner: isOwner,
                        youtubeUrl: section.youtubeUrl,
                      ),
                    ] else if (section.title == 'Confirmation') ...[
                      _jurisdictionNotice(processRegion),
                      const SizedBox(height: 12),
                      PhotoSection(
                        sectionId: section.id,
                        estateId: estateId,
                        isOwner: isOwner,
                        defaultAsset:
                            'assets/images/defaults/default_confirmation.jpeg',
                        sectionTitle: displayTitle,
                        headerTrailing: _disclaimerLink(context),
                      ),
                      const SizedBox(height: 28),
                      ConfirmationDashboard(isOwner: isOwner),
                      const SizedBox(height: 28),
                      SongForThePageSection(
                        youtubeUrl: section.youtubeUrl,
                        sectionId: section.id,
                        isOwner: isOwner,
                      ),
                    ] else if (section.title == 'Cars') ...[
                      PhotoSection(
                        sectionId: section.id,
                        estateId: estateId,
                        isOwner: isOwner,
                        defaultAsset:
                            'assets/images/defaults/default_cars.jpeg',
                        sectionTitle: section.title,
                      ),
                      const SizedBox(height: 28),
                      CarsDashboard(processRegion: processRegion),
                      const SizedBox(height: 28),
                      SongForThePageSection(
                        youtubeUrl: section.youtubeUrl,
                        sectionId: section.id,
                        isOwner: isOwner,
                      ),
                    ] else if (section.title == 'Funeral Arrangements') ...[
                      PhotoSection(
                        sectionId: section.id,
                        estateId: estateId,
                        isOwner: isOwner,
                        defaultAsset:
                            'assets/images/defaults/default_funeral.jpeg',
                        sectionTitle: section.title,
                      ),
                      const SizedBox(height: 28),
                      FuneralArrangementsDashboard(
                        estateId: estateId,
                        isOwner: isOwner,
                      ),
                      const SizedBox(height: 28),
                      SongForThePageSection(
                        youtubeUrl: section.youtubeUrl,
                        sectionId: section.id,
                        isOwner: isOwner,
                      ),
                    ] else if (config.title == 'Running the House') ...[
                      PhotoSection(
                        sectionId: section.id,
                        estateId: estateId,
                        isOwner: isOwner,
                        defaultAsset:
                            'assets/images/defaults/default_running_house.jpeg',
                        sectionTitle: config.title,
                      ),
                      const SizedBox(height: 28),
                      RunningTheHousesDashboard(
                        estateId: estateId,
                        isOwner: isOwner,
                      ),
                      const SizedBox(height: 28),
                      SongForThePageSection(
                        youtubeUrl: section.youtubeUrl,
                        sectionId: section.id,
                        isOwner: isOwner,
                      ),
                    ] else if (section.title == 'Who to Notify') ...[
                      PhotoSection(
                        sectionId: section.id,
                        estateId: estateId,
                        isOwner: isOwner,
                        defaultAsset:
                            'assets/images/defaults/default_who_to_notify.jpeg',
                        sectionTitle: section.title,
                      ),
                      const SizedBox(height: 24),
                      SongForThePageSection(
                        youtubeUrl: section.youtubeUrl,
                        sectionId: section.id,
                        isOwner: isOwner,
                      ),
                    ] else ...[
                      SongForThePageSection(
                        youtubeUrl: section.youtubeUrl,
                        sectionId: section.id,
                        isOwner: isOwner,
                      ),
                    ],
                    const SizedBox(height: 24),
                    ChecklistSection(
                      sectionId: section.id,
                      isOwner: isOwner,
                    ),
                    const SizedBox(height: 24),
                    NotesSection(
                      sectionId: section.id,
                      isOwner: isOwner,
                    ),
                    const SizedBox(height: 24),
                    AttachmentsSection(
                      sectionId: section.id,
                      estateId: estateId,
                      isOwner: isOwner,
                    ),
                    const SizedBox(height: 32),
                  ],
                );
              },
            ),
        );

        if (embedded) return body;

        return Scaffold(
          appBar: AppBar(
            title: Text(displayTitle),
            backgroundColor: Theme.of(context).colorScheme.surface,
            surfaceTintColor: Colors.transparent,
            actions: [
              if (config.infoText.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.info_outline),
                  tooltip: 'About this page',
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: Text(displayTitle),
                      content: Text(
                        config.infoText,
                        style: const TextStyle(fontSize: 15, height: 1.4),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Close'),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          body: body,
        );
      },
    );
  }
}
