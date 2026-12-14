import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../config/build_flags.dart';
import '../models/who_to_notify.dart';
import '../repositories/sections_repository.dart';
import '../repositories/who_to_notify_repository.dart';
import '../services/estate_service.dart';
import '../theme/app_palette.dart';
import 'who_to_notify_detail_view.dart';
import 'widgets/attachments_section.dart';
import 'widgets/checklist_section.dart';
import 'widgets/contacts_section.dart';
import 'widgets/notes_section.dart';
import 'widgets/photo_section.dart';
import 'widgets/song_for_the_page_section.dart';

final whoToNotifyListProvider =
    FutureProvider.autoDispose<List<WhoToNotify>>((ref) async {
  final repo = ref.watch(whoToNotifyRepositoryProvider);
  final estateId = await ref.watch(estateIdProvider.future);
  if (estateId.isEmpty) return [];
  return repo.fetchAll(estateId);
});

class WhoToNotifyListView extends ConsumerWidget {
  /// When true the page renders without its own [Scaffold]/[AppBar], and each
  /// organisation expands in place rather than pushing a detail route, so the
  /// desktop desk can mount it inside a pane.
  final bool embedded;

  const WhoToNotifyListView({super.key, this.embedded = false});

  /// Wraps a loading/error/empty placeholder in a bare [Scaffold] for the
  /// pushed-route case, or returns it untouched when embedded in a desk pane.
  Widget _stateFrame(Widget child) =>
      embedded ? child : Scaffold(body: child);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = sectionConfigByTitle('Who to Notify');
    final asyncEstateId = ref.watch(estateIdProvider);
    final asyncIsOwner = ref.watch(isOwnerProvider);
    final simulatedRole =
        devToolsEnabled ? ref.watch(simulatedRoleProvider) : null;

    return asyncEstateId.when(
      loading: () =>
          _stateFrame(const Center(child: CircularProgressIndicator())),
      error: (error, _) => _stateFrame(Center(child: Text('Error: $error'))),
      data: (estateId) {
        if (estateId.isEmpty) {
          return _stateFrame(const Center(child: Text('No estate found.')));
        }
        final asyncEntries = ref.watch(whoToNotifyListProvider);
        final asyncSection = ref.watch(wtnSectionProvider(estateId));
        final isOwner = simulatedRole == null
            ? asyncIsOwner.valueOrNull ?? false
            : simulatedRole == 'owner';

        final body = Container(
          decoration: BoxDecoration(
            gradient: AppPalette.of(context).backgroundGradient,
          ),
          child: asyncSection.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => Center(child: Text('Error: $error')),
              data: (section) {
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    PhotoSection(
                      sectionId: section.id,
                      estateId: estateId,
                      isOwner: isOwner,
                      defaultAsset:
                          'assets/images/defaults/default_who_to_notify.jpeg',
                      sectionTitle: 'Who to Notify',
                    ),
                    const SizedBox(height: 24),
                    ContactsSection(
                      estateId: estateId,
                      isOwner: isOwner,
                    ),
                    const SizedBox(height: 24),
                    const _LifeLedgerCallout(),
                    const SizedBox(height: 16),
                    _StaticOrgCard.lifeLedger(),
                    const SizedBox(height: 24),
                    // Entries list loads independently so the Memory photo
                    // and section content render without waiting for it.
                    asyncEntries.when(
                      loading: () => const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                      error: (error, _) => Center(
                        child: Column(
                          children: [
                            Icon(Icons.error_outline,
                                size: 40,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant),
                            const SizedBox(height: 8),
                            Text('Error: $error', textAlign: TextAlign.center),
                            TextButton(
                              onPressed: () =>
                                  ref.invalidate(whoToNotifyListProvider),
                              child: const Text('Retry'),
                            ),
                          ],
                        ),
                      ),
                      data: (entries) {
                        if (entries.isEmpty) {
                          return _EmptyState(
                            onAdd: isOwner
                                ? () => _showAddDialog(
                                      context,
                                      ref,
                                      estateId,
                                    )
                                : null,
                          );
                        }
                        return Column(
                          children: [
                            if (isOwner)
                              _AddOrganisationButton(
                                onAdd: () => _showAddDialog(
                                  context,
                                  ref,
                                  estateId,
                                ),
                              ),
                            ...entries.map((entry) => _EntryCard(
                                  entry: entry,
                                  embedded: embedded,
                                  onTap: () => context.push(
                                    '/who-to-notify/${entry.whoToNotifyId}',
                                  ),
                                )),
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 24),
                    _StaticOrgCard.digitalSubscriptions(),
                    const SizedBox(height: 24),
                    const _AppleAccountInstructions(),
                    const SizedBox(height: 24),
                    SongForThePageSection(
                      youtubeUrl: section.youtubeUrl,
                      sectionId: section.id,
                      isOwner: isOwner,
                    ),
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
            title: const Text('Who to Notify'),
            backgroundColor: Theme.of(context).colorScheme.surface,
            surfaceTintColor: Colors.transparent,
            actions: [
              if ((config?.infoText ?? '').isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.info_outline),
                  tooltip: 'About this page',
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: const Text('Who to Notify'),
                      content: Text(
                        config!.infoText,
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

  Future<void> _showAddDialog(
    BuildContext context,
    WidgetRef ref,
    String estateId,
  ) async {
    final simulatedRole =
        devToolsEnabled ? ref.read(simulatedRoleProvider) : null;
    final canAdd = simulatedRole == null
        ? await ref.read(isOwnerProvider.future)
        : simulatedRole == 'owner';
    if (!context.mounted) return;

    final currentSimulatedRole =
        devToolsEnabled ? ref.read(simulatedRoleProvider) : null;
    if (!canAdd ||
        (currentSimulatedRole != null && currentSimulatedRole != 'owner')) {
      return;
    }
    if (estateId.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No estate found. Create one first.')),
      );
      return;
    }

    var companyName = '';
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add organisation'),
        content: TextFormField(
          initialValue: companyName,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          decoration: const InputDecoration(labelText: 'Company name'),
          onChanged: (value) => companyName = value,
          onFieldSubmitted: (value) => Navigator.of(ctx).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(companyName),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    if (!context.mounted) return;

    if (result != null && result.trim().isNotEmpty) {
      final repo = ref.read(whoToNotifyRepositoryProvider);
      await repo.insert(WhoToNotify(
        whoToNotifyId: '',
        estateId: estateId,
        companyName: result.trim(),
        createdAt: DateTime.now(),
      ));
      if (!context.mounted) return;
      ref.invalidate(whoToNotifyListProvider);
    }
  }
}

class _AddOrganisationButton extends StatelessWidget {
  final VoidCallback onAdd;

  const _AddOrganisationButton({required this.onAdd});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: ElevatedButton.icon(
        onPressed: onAdd,
        icon: const Icon(Icons.add, size: 20),
        label: const Text('Add new organisation'),
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFF3A8D5A),
          foregroundColor: Colors.white,
          minimumSize: const Size.fromHeight(48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
    );
  }
}

class _EntryCard extends StatefulWidget {
  final WhoToNotify entry;
  final VoidCallback onTap;

  /// When true the card expands the organisation detail in place rather than
  /// pushing the detail route, so the desk pane keeps its own navigation.
  final bool embedded;

  const _EntryCard({
    required this.entry,
    required this.onTap,
    this.embedded = false,
  });

  @override
  State<_EntryCard> createState() => _EntryCardState();
}

class _EntryCardState extends State<_EntryCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final card = Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: widget.embedded
            ? () => setState(() => _expanded = !_expanded)
            : widget.onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: entry.icon == Icons.notifications
                      ? Theme.of(context).colorScheme.surfaceContainerHighest
                      : const Color(0xFF3A8D5A).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  entry.icon,
                  color: const Color(0xFF3A8D5A),
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.companyName,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                    if (entry.contactNumber != null &&
                        entry.contactNumber!.isNotEmpty)
                      Text(
                        entry.contactNumber!,
                        style: TextStyle(
                          fontSize: 13,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                  ],
                ),
              ),
              Icon(
                widget.embedded
                    ? (_expanded ? Icons.expand_less : Icons.expand_more)
                    : Icons.chevron_right,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );

    if (!widget.embedded) return card;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        card,
        if (_expanded)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: const Color(0xFF3A8D5A).withValues(alpha: 0.35),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: WhoToNotifyDetailView(
              whoToNotifyId: entry.whoToNotifyId,
              embedded: true,
              onClose: () => setState(() => _expanded = false),
              onDeleted: () => setState(() => _expanded = false),
            ),
          ),
      ],
    );
  }
}

class _LifeLedgerCallout extends StatelessWidget {
  const _LifeLedgerCallout();

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppPalette.of(context).cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.purple.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(12),
            ),
            child:
                const Icon(Icons.auto_awesome, color: Colors.purple, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Start with Life Ledger first',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'It bulk-notifies dozens of companies automatically using the accounts below. Only a few exceptions require direct calls.',
                  style: TextStyle(
                    fontSize: 14,
                    color: Theme.of(context).colorScheme.onSurface,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Static organisation cards cloned from the FamilyPrep (iOS) WTN seed data.
/// These are not user-editable entries — they're fixed reference cards for
/// Life Ledger, Digital Subscriptions and Computers.
class _StaticOrgCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color? tint;
  final String? leadParagraph;
  final String? linkLabel;
  final String? linkUrl;
  final List<String> notes;

  const _StaticOrgCard({
    required this.title,
    required this.icon,
    this.tint,
    this.leadParagraph,
    this.linkLabel,
    this.linkUrl,
    required this.notes,
  });

  factory _StaticOrgCard.lifeLedger() => const _StaticOrgCard(
        title: 'Life Ledger',
        icon: Icons.layers,
        tint: Colors.purple,
        leadParagraph:
            'This secure, free online service allows you to report a death to multiple commercial companies all at once.',
        linkLabel: 'Open Official Portal',
        linkUrl: 'https://lifeledger.com/',
        notes: [
          'Automatically notifies banks, savings, utilities and other places in one go.',
          'Completely free — just bring the company names and account numbers listed below.',
          'Exceptions: Some organisations may not be on Life Ledger — follow their individual sections.',
        ],
      );

  factory _StaticOrgCard.digitalSubscriptions() => const _StaticOrgCard(
        title: 'Digital Subscriptions (Amazon, Apple, etc.)',
        icon: Icons.credit_card,
        tint: null,
        notes: [
          'Amazon, Apple, Netflix and others should be setup as Organisations, just like a bank account.  Typically an email is the account number. A direct debit or recurring card payment should get cancelled automatically by the bank, but best to notify and cancel the service.',
          "Life Ledger can probably help with Netflix, but typically the others will need a call or livechat.  Check the Organisation entry.",
        ],
      );

  Future<void> _openLink(BuildContext context) async {
    if (linkUrl == null) return;
    final uri = Uri.parse(linkUrl!);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final effectiveTint = tint ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: effectiveTint.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: effectiveTint, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: AppPalette.of(context).cardSurface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant),
          ),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (leadParagraph != null) ...[
                Text(
                  leadParagraph!,
                  style: TextStyle(
                    fontSize: 15,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 14),
              ],
              if (linkLabel != null && linkUrl != null) ...[
                InkWell(
                  onTap: () => _openLink(context),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        vertical: 10, horizontal: 12),
                    decoration: BoxDecoration(
                      color: effectiveTint.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.public, color: effectiveTint, size: 18),
                        const SizedBox(width: 8),
                        Text(
                          linkLabel!,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: effectiveTint,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(Icons.open_in_new,
                            color: effectiveTint.withValues(alpha: 0.8), size: 16),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
              ],
              for (var i = 0; i < notes.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: effectiveTint.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.info, color: effectiveTint, size: 18),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          notes[i],
                          style: TextStyle(
                            fontSize: 14,
                            color: Theme.of(context).colorScheme.onSurface,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _AppleAccountInstructions extends StatelessWidget {
  const _AppleAccountInstructions();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: const Color(0xFF007AFF).withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(10),
              ),
              child:
                  const Icon(Icons.apple, color: Color(0xFF007AFF), size: 22),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'How to Access My Apple Account',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurface,
                  height: 1.2,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: AppPalette.of(context).cardSurface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
            color: Theme.of(context).colorScheme.outlineVariant),
          ),
          padding: const EdgeInsets.all(16),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Step(
                number: '1',
                title: 'Locate Your Legacy Access Key',
                body:
                    'You will have either received an iMessage or an email with the access key.',
                bullets: [
                  'For iPhone users, go to: Settings → {Your Name} → Sign in & Security → Legacy Contact → Access Key → {My Name}',
                ],
              ),
              SizedBox(height: 18),
              _Step(
                number: '2',
                title: 'Request Access Online',
                bullets: [
                  'Go to digital-legacy.apple.com on any web browser (phone, tablet, PC, or Mac).',
                  'Click Request Access.',
                  'Sign in using your own Apple Account (if you don\'t have one, you can create a free account on that screen).',
                  'Enter or scan your Legacy Access Key.',
                ],
              ),
              SizedBox(height: 18),
              _Step(
                number: '3',
                title: 'Submit Required Documents',
                bullets: [
                  'Apple will ask you to upload a clear photo or copy of the official Death Certificate.',
                  'Submit the request.',
                ],
              ),
              SizedBox(height: 18),
              _Step(
                number: '4',
                title: 'What Happens Next?',
                bullets: [
                  'Apple\'s legal and support team will review the death certificate (this usually takes 2 to 5 business days).',
                  'Once approved, you will receive an email from Apple with a secure link to log in and download all my photos, messages, files, and account data.',
                  'Unlocking Hardware: Approval automatically removes the Activation Lock from my iPhone and Mac, allowing the devices to be safely reset and repurposed or sold.',
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Step extends StatelessWidget {
  final String number;
  final String title;
  final String? body;
  final List<String> bullets;

  const _Step({
    required this.number,
    required this.title,
    this.body,
    this.bullets = const [],
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 26,
          height: 26,
          decoration: const BoxDecoration(
            color: Color(0xFF007AFF),
            shape: BoxShape.circle,
          ),
          child: Center(
            child: Text(
              number,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              if (body != null) ...[
                const SizedBox(height: 6),
                Text(
                  body!,
                  style: TextStyle(
                    fontSize: 14,
                    color: Theme.of(context).colorScheme.onSurface,
                    height: 1.4,
                  ),
                ),
              ],
              if (bullets.isNotEmpty) ...[
                const SizedBox(height: 8),
                ...bullets.map(
                  (b) => Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.onSurface,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            b,
                            style: TextStyle(
                              fontSize: 14,
                              color: Theme.of(context).colorScheme.onSurface,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _EmptyState extends StatelessWidget {
  final VoidCallback? onAdd;

  const _EmptyState({required this.onAdd});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.notifications_none,
              size: 64,
              color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(height: 16),
          Text(
            'No organisations yet',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            onAdd == null
                ? 'The estate owner can add organisations here.'
                : 'Add companies to notify about the estate.',
            style:
                TextStyle(color: Theme.of(context).colorScheme.onSurface),
          ),
          if (onAdd != null) ...[
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add),
              label: const Text('Add organisation'),
            ),
          ],
        ],
      ),
    );
  }
}
