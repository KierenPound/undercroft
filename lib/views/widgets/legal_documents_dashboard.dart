import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:pdfx/pdfx.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/attachment.dart';
import '../../models/prep_section.dart';
import '../../repositories/sections_repository.dart';
import '../../services/contact_picker_service.dart';
import '../../services/estate_service.dart';
import '../../services/media_pipeline.dart';
import '../../theme/app_palette.dart';
import '../biometric_lock_gate.dart';
import 'attachments_section.dart';
import 'song_for_the_page_section.dart';

/// Legal Documents rich-media dashboard.
///
/// Cloned from the FamilyPrep (iOS) `LegalDocumentsDashboardView`. Contains
/// (from the Wills section up to just before "Song for the page"):
/// 1. Wills & Codicils — Solicitor contact (editable phone/email/URL) + a Wills
///    gallery (up to 2 PDFs) and a Codicils gallery (up to 2 PDFs).
/// 2. Title Deeds (House Deeds) — gallery of up to 5 PDFs.
class LegalDocumentsDashboard extends ConsumerStatefulWidget {
  final String sectionId;
  final String estateId;
  final bool isOwner;
  final String youtubeUrl;

  const LegalDocumentsDashboard({
    super.key,
    required this.sectionId,
    required this.estateId,
    required this.isOwner,
    required this.youtubeUrl,
  });

  @override
  ConsumerState<LegalDocumentsDashboard> createState() =>
      _LegalDocumentsDashboardState();
}

class _LegalDocumentsDashboardState
    extends ConsumerState<LegalDocumentsDashboard> with WidgetsBindingObserver {
  bool _uploading = false;

  void _showFileTooLarge(String fileName) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '$fileName is over the 150 MB file limit. Choose a smaller file.',
        ),
      ),
    );
  }

  final _introController = TextEditingController();
  final _introFocusNode = FocusNode();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _urlController = TextEditingController();
  bool _initialized = false;
  Timer? _saveTimer;
  String _lastSavedIntro = '';
  String _lastSavedPhone = '';
  String _lastSavedEmail = '';
  String _lastSavedUrl = '';

  static const int _maxWills = 2;
  static const int _maxCodicils = 2;
  static const int _maxDeeds = 5;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _flushPendingSave();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flushPendingSave();
    _introFocusNode.dispose();
    _introController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  String get _effectiveIntro => _introController.text;

  String get _effectivePhone => _phoneController.text.trim();

  String get _effectiveEmail => _emailController.text.trim();

  String get _effectiveUrl => _urlController.text.trim();

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), _saveContact);
  }

  void _flushPendingSave() {
    if (!(_saveTimer?.isActive ?? false)) return;
    _saveTimer?.cancel();
    _saveTimer = null;
    unawaited(_saveContact());
  }

  Future<void> _saveContact() async {
    final intro = _introController.text;
    final phone = _phoneController.text.trim();
    final email = _emailController.text.trim();
    final url = _urlController.text.trim();
    if (intro == _lastSavedIntro &&
        phone == _lastSavedPhone &&
        email == _lastSavedEmail &&
        url == _lastSavedUrl) {
      return;
    }

    final repo = ref.read(sectionsRepositoryProvider);
    try {
      final section = ref.read(sectionProvider(widget.sectionId)).valueOrNull;
      if (section != null) {
        await repo.updateSection(
          section.copyWith(
            solicitorIntro: intro,
            solicitorPhone: phone,
            solicitorEmail: email,
            solicitorUrl: url,
          ),
        );
        _lastSavedIntro = intro;
        _lastSavedPhone = phone;
        _lastSavedEmail = email;
        _lastSavedUrl = url;
        if (mounted) ref.invalidate(sectionProvider(widget.sectionId));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Failed to save Legal Documents details')),
        );
      }
    }
  }

  /// Opens the OS contact picker and fills in the solicitor's phone and email.
  /// Cancelling, or a picker error, leaves the fields untouched; fields the
  /// contact did not provide keep any text already typed. The change is
  /// auto-saved through the same debounced path as manual edits.
  Future<void> _importFromContacts() async {
    final picked = await const ContactPickerService().pick(context);
    if (!mounted || picked == null) return;
    if (picked.phone != null) _phoneController.text = picked.phone!;
    if (picked.email != null) _emailController.text = picked.email!;
    _scheduleSave();
  }

  List<Attachment> _filterAttachments(
    List<Attachment> attachments,
    String prefix,
  ) {
    final list = attachments
        .where((a) => a.fileName.toLowerCase().startsWith(prefix))
        .toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return list;
  }

  Future<void> _pickPdfs({
    required String prefix,
    required int maxCount,
  }) async {
    final existing =
        ref.read(attachmentsProvider(widget.sectionId)).valueOrNull ??
            <Attachment>[];
    final currentCount = existing
        .where((a) => a.fileName.toLowerCase().startsWith(prefix))
        .length;

    if (currentCount >= maxCount) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('You can upload up to $maxCount PDFs'),
        ),
      );
      return;
    }

    final result = await BiometricLockGate.suppressCoverWhile(
      () => FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['pdf'],
        allowMultiple: true,
      ),
    );
    if (result == null || result.files.isEmpty) return;

    setState(() => _uploading = true);
    final repo = ref.read(sectionsRepositoryProvider);

    final availableSlots = maxCount - currentCount;
    final toUpload = result.files.take(availableSlots).toList();

    for (var i = 0; i < toUpload.length; i++) {
      final file = toUpload[i];
      try {
        if (file.size > SectionsRepository.maxAttachmentBytes) {
          _showFileTooLarge(file.name);
          continue;
        }

        var bytes = file.bytes;
        if (bytes == null && file.path != null) {
          final source = File(file.path!);
          if (await source.length() > SectionsRepository.maxAttachmentBytes) {
            _showFileTooLarge(file.name);
            continue;
          }
          bytes = await source.readAsBytes();
        }
        if (bytes == null) continue;
        if (bytes.length > SectionsRepository.maxAttachmentBytes) {
          _showFileTooLarge(file.name);
          continue;
        }
        await repo.uploadAttachment(
          sectionId: widget.sectionId,
          estateId: widget.estateId,
          fileName: '$prefix${currentCount + i + 1}_${file.name}',
          type: AttachmentType.pdf,
          bytes: bytes,
          mimeType: 'application/pdf',
          thumbnailBytes:
              await ref.read(mediaPipelineProvider).thumbnailForPdf(bytes),
        );
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Failed to upload ${file.name}')),
          );
        }
      }
    }

    if (mounted) {
      setState(() => _uploading = false);
      ref.invalidate(attachmentsProvider(widget.sectionId));
    }
  }

  Future<void> _deleteAttachment(Attachment attachment) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete PDF?'),
        content: const Text('This will permanently remove the file.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final repo = ref.read(sectionsRepositoryProvider);
    try {
      await repo.deleteAttachment(attachment);
      ref.invalidate(attachmentsProvider(widget.sectionId));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to delete PDF')),
        );
      }
    }
  }

  Future<void> _launch(String url) async {
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }

  @override
  Widget build(BuildContext context) {
    final asyncSection = ref.watch(sectionProvider(widget.sectionId));
    asyncSection.maybeWhen(
      data: (section) {
        if (!_initialized) {
          _introController.text = section.solicitorIntro.isNotEmpty
              ? section.solicitorIntro
              : PrepSection.defaultSolicitorIntro;
          _lastSavedIntro = _introController.text;
          _phoneController.text = section.solicitorPhone;
          _emailController.text = section.solicitorEmail;
          _urlController.text = section.solicitorUrl;
          _lastSavedPhone = section.solicitorPhone;
          _lastSavedEmail = section.solicitorEmail;
          _lastSavedUrl = section.solicitorUrl;
          _initialized = true;
        }
      },
      orElse: () {},
    );

    final attachments =
        ref.watch(attachmentsProvider(widget.sectionId)).valueOrNull ??
            <Attachment>[];
    final processRegion = ref.watch(estateProcessRegionProvider).valueOrNull ??
        EstateProcessRegion.scotland;
    final wills = _filterAttachments(attachments, 'will_');
    final codicils = _filterAttachments(attachments, 'codicil_');
    final deeds = _filterAttachments(attachments, 'deed_');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildWillsSection(wills, codicils),
        const SizedBox(height: 28),
        _buildTitleDeedsSection(deeds, processRegion),
        const SizedBox(height: 28),
        SongForThePageSection(
          youtubeUrl: widget.youtubeUrl,
          sectionId: widget.sectionId,
          isOwner: widget.isOwner,
        ),
      ],
    );
  }

  // MARK: - Section helpers

  Widget _sectionHeader({
    required String title,
    required IconData icon,
    required Color tint,
  }) {
    return Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: tint.withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: tint, size: 20),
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
    );
  }

  Widget _card({required Widget child}) {
    return Container(
      decoration: BoxDecoration(
        color: AppPalette.of(context).cardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: child,
    );
  }

  Widget _pillButton({
    required IconData icon,
    required String label,
    required Color tint,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: tint.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: tint.withValues(alpha: 0.25)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: tint),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _editableContactField({
    required TextEditingController controller,
    required IconData icon,
    required Color tint,
    required String hint,
    required TextInputType keyboardType,
    required IconData actionIcon,
    required VoidCallback onAction,
    Widget? trailing,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tint.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          const SizedBox(width: 12),
          Icon(icon, size: 18, color: tint),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: controller,
              keyboardType: keyboardType,
              onChanged: (_) => _scheduleSave(),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
                border: InputBorder.none,
                contentPadding:
                    const EdgeInsets.symmetric(vertical: 12, horizontal: 0),
                isDense: true,
              ),
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
          if (trailing != null) trailing,
          IconButton(
            icon: Icon(actionIcon, size: 18, color: tint),
            onPressed: onAction,
          ),
        ],
      ),
    );
  }

  // MARK: - Wills

  Widget _buildWillsSection(
    List<Attachment> wills,
    List<Attachment> codicils,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(
          title: 'Wills & Codicils',
          icon: Icons.draw,
          tint: Colors.purple,
        ),
        const SizedBox(height: 14),
        _card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                widget.isOwner
                    ? TextField(
                        controller: _introController,
                        focusNode: _introFocusNode,
                        maxLines: null,
                        minLines: 1,
                        textCapitalization: TextCapitalization.sentences,
                        onChanged: (_) => _scheduleSave(),
                        decoration: const InputDecoration(
                          hintText:
                              'Add a short note about where these papers are kept...',
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.zero,
                        ),
                        style: TextStyle(
                            fontSize: 15, color: Theme.of(context).colorScheme.onSurface),
                      )
                    : Text(
                        _effectiveIntro,
                        style: TextStyle(
                            fontSize: 15, color: Theme.of(context).colorScheme.onSurface),
                      ),
                const SizedBox(height: 14),
                const Divider(height: 1),
                const SizedBox(height: 14),
                _buildSubHeading(
                  icon: Icons.account_balance_rounded,
                  title: 'Contact Solicitors',
                  tint: Colors.purple,
                ),
                const SizedBox(height: 10),
                if (widget.isOwner) ...[
                  _editableContactField(
                    controller: _phoneController,
                    icon: Icons.phone,
                    tint: Colors.green,
                    hint: 'Phone',
                    keyboardType: TextInputType.phone,
                    actionIcon: Icons.call,
                    onAction: () => _launch('tel:$_effectivePhone'),
                    trailing: ContactImportButton(
                      tint: Colors.purple,
                      onPressed: _importFromContacts,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _editableContactField(
                    controller: _emailController,
                    icon: Icons.email,
                    tint: Colors.blue,
                    hint: 'Email',
                    keyboardType: TextInputType.emailAddress,
                    actionIcon: Icons.send,
                    onAction: () => _launch('mailto:$_effectiveEmail'),
                  ),
                  const SizedBox(height: 8),
                  _editableContactField(
                    controller: _urlController,
                    icon: Icons.public_rounded,
                    tint: Colors.teal,
                    hint: 'Website',
                    keyboardType: TextInputType.url,
                    actionIcon: Icons.open_in_new_rounded,
                    onAction: () => _launch(_effectiveUrl),
                  ),
                ] else if (_effectivePhone.isNotEmpty ||
                    _effectiveEmail.isNotEmpty ||
                    _effectiveUrl.isNotEmpty)
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      if (_effectivePhone.isNotEmpty)
                        _pillButton(
                          icon: Icons.phone,
                          label: _effectivePhone,
                          tint: Colors.green,
                          onTap: () => _launch('tel:$_effectivePhone'),
                        ),
                      if (_effectiveEmail.isNotEmpty)
                        _pillButton(
                          icon: Icons.email,
                          label: _effectiveEmail,
                          tint: Colors.blue,
                          onTap: () => _launch('mailto:$_effectiveEmail'),
                        ),
                      if (_effectiveUrl.isNotEmpty)
                        _pillButton(
                          icon: Icons.public_rounded,
                          label: _effectiveUrl.replaceFirst(
                              RegExp(r'^https?://'), ''),
                          tint: Colors.teal,
                          onTap: () => _launch(_effectiveUrl),
                        ),
                    ],
                  ),
                const SizedBox(height: 14),
                const Divider(height: 1),
                const SizedBox(height: 14),
                _buildSubHeading(
                  icon: Icons.description,
                  title: 'Wills',
                  tint: Colors.purple,
                ),
                const SizedBox(height: 8),
                _tipRow(
                  'Tap any card below to open and read the full Will PDF.',
                  Colors.purple,
                ),
                const SizedBox(height: 12),
                _buildPdfGrid(
                  attachments: wills,
                  maxCount: _maxWills,
                  tint: Colors.purple,
                  emptyOwnerText: 'Upload up to $_maxWills Will PDFs.',
                  emptyViewerText: 'No Will PDFs uploaded yet.',
                  addLabel: 'Add Will PDFs',
                  prefix: 'will_',
                ),
                const SizedBox(height: 14),
                const Divider(height: 1),
                const SizedBox(height: 14),
                _buildSubHeading(
                  icon: Icons.article_rounded,
                  title: 'Codicils',
                  tint: Colors.purple,
                ),
                const SizedBox(height: 8),
                _tipRow(
                  'Tap any card below to open and read the full Codicil PDF.',
                  Colors.purple,
                ),
                const SizedBox(height: 12),
                _buildPdfGrid(
                  attachments: codicils,
                  maxCount: _maxCodicils,
                  tint: Colors.purple,
                  emptyOwnerText: 'Upload up to $_maxCodicils Codicil PDFs.',
                  emptyViewerText: 'No Codicil PDFs uploaded yet.',
                  addLabel: 'Add Codicil PDFs',
                  prefix: 'codicil_',
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // MARK: - Title Deeds

  Widget _buildTitleDeedsSection(
    List<Attachment> deeds,
    EstateProcessRegion processRegion,
  ) {
    final introText = processRegion == EstateProcessRegion.ewni
        ? 'Below are the official title registers and plans from '
            'HM Land Registry.'
        : 'Below are the official title sheets and plans from '
            'Scotland Land Information Service.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(
          title: 'Title Deeds',
          icon: Icons.house_rounded,
          tint: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        const SizedBox(height: 14),
        _card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  introText,
                  style:
                      TextStyle(fontSize: 15, color: Theme.of(context).colorScheme.onSurface),
                ),
                const SizedBox(height: 14),
                const Divider(height: 1),
                const SizedBox(height: 14),
                _tipRow(
                  'Tap any card below to open and read the full Land '
                  'Registry PDF.',
                  Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 12),
                _buildPdfGrid(
                  attachments: deeds,
                  maxCount: _maxDeeds,
                  tint: Theme.of(context).colorScheme.onSurfaceVariant,
                  emptyOwnerText: 'Upload up to $_maxDeeds Title Deed PDFs.',
                  emptyViewerText: 'No Title Deed PDFs uploaded yet.',
                  addLabel: 'Add Title Deed PDFs',
                  prefix: 'deed_',
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // MARK: - Shared sub-components

  Widget _buildSubHeading({
    required IconData icon,
    required String title,
    required Color tint,
  }) {
    return Row(
      children: [
        Icon(icon, size: 18, color: tint),
        const SizedBox(width: 8),
        Text(
          title,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
      ],
    );
  }

  Widget _tipRow(String text, Color tint) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.lightbulb, size: 14, color: Colors.amber),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  Widget _buildPdfGrid({
    required List<Attachment> attachments,
    required int maxCount,
    required Color tint,
    required String emptyOwnerText,
    required String emptyViewerText,
    required String addLabel,
    required String prefix,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (attachments.isNotEmpty)
          _pdfTileRow(attachments, tint)
        else
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
            ),
            child: Column(
              children: [
                Icon(Icons.picture_as_pdf,
                    size: 36, color: Theme.of(context).colorScheme.onSurfaceVariant),
                const SizedBox(height: 8),
                Text(
                  widget.isOwner ? emptyOwnerText : emptyViewerText,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        if (widget.isOwner) ...[
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: _uploading || attachments.length >= maxCount
                  ? null
                  : () => _pickPdfs(prefix: prefix, maxCount: maxCount),
              icon: _uploading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.add, color: Colors.white),
              label: Text(
                _uploading
                    ? 'Uploading...'
                    : attachments.length >= maxCount
                        ? 'Maximum reached ($maxCount)'
                        : addLabel,
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: tint,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// Renders the PDF tiles in a 2-column grid, matching the iOS layout where
  /// each tile is a square (tileSide x tileSide) thumbnail + title.
  Widget _pdfTileRow(List<Attachment> attachments, Color tint) {
    final rows = <Widget>[];
    for (var i = 0; i < attachments.length; i += 2) {
      final end = (i + 2 > attachments.length) ? attachments.length : i + 2;
      final rowItems = attachments.sublist(i, end);
      rows.add(
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _pdfTile(rowItems[0], tint)),
            if (rowItems.length > 1) ...[
              const SizedBox(width: 12),
              Expanded(child: _pdfTile(rowItems[1], tint)),
            ] else
              const Expanded(child: SizedBox.shrink()),
          ],
        ),
      );
      if (i + 2 < attachments.length) {
        rows.add(const SizedBox(height: 12));
      }
    }
    return Column(children: rows);
  }

  Widget _pdfTile(Attachment attachment, Color tint) {
    // Strip the numeric prefix (e.g. "will_1_") for display.
    final displayName = attachment.fileName
        .replaceFirst(RegExp(r'^(will|codicil|deed)_\d+_'), '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          onTap: () => _openPdf(attachment),
          child: Stack(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: double.infinity,
                  child: AspectRatio(
                    aspectRatio: 1,
                    child: attachment.thumbnailUrl.isNotEmpty
                        ? Image.network(
                            attachment.thumbnailUrl,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) =>
                                _PdfThumbnail(url: attachment.downloadUrl),
                          )
                        : _PdfThumbnail(url: attachment.downloadUrl),
                  ),
                ),
              ),
              if (widget.isOwner)
                Positioned(
                  top: 4,
                  left: 4,
                  child: GestureDetector(
                    onTap: () => _deleteAttachment(attachment),
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: const BoxDecoration(
                        color: Colors.red,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.close,
                          color: Colors.white, size: 12),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Text(
          displayName,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          children: [
            Icon(Icons.picture_as_pdf, size: 11, color: tint),
            const SizedBox(width: 3),
            Text(
              'Tap to open PDF',
              style: TextStyle(fontSize: 11, color: tint),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _openPdf(Attachment attachment) async {
    if (attachment.downloadUrl.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _FullscreenPdfViewer(attachment: attachment),
      ),
    );
  }
}

// MARK: - Fullscreen PDF viewer

class _FullscreenPdfViewer extends StatefulWidget {
  final Attachment attachment;

  const _FullscreenPdfViewer({required this.attachment});

  @override
  State<_FullscreenPdfViewer> createState() => _FullscreenPdfViewerState();
}

class _FullscreenPdfViewerState extends State<_FullscreenPdfViewer> {
  PdfController? _controller;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final response = await http
          .get(Uri.parse(widget.attachment.downloadUrl))
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }
      final doc = await PdfDocument.openData(response.bodyBytes);
      if (!mounted) {
        await doc.close();
        return;
      }
      setState(() {
        _controller = PdfController(document: Future.value(doc));
        _loading = false;
      });
    } on TimeoutException {
      if (mounted) {
        setState(() {
          _error =
              'The request timed out. Check your connection and try again.';
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Please check your connection and try again.';
          _loading = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.white),
        title: Text(
          widget.attachment.fileName
              .replaceFirst(RegExp(r'^(will|codicil|deed)_\d+_'), ''),
          style: const TextStyle(color: Colors.white, fontSize: 16),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      'Failed to load PDF: $_error',
                      style: const TextStyle(color: Colors.white),
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : PdfView(
                  controller: _controller!,
                  scrollDirection: Axis.horizontal,
                ),
    );
  }
}

// MARK: - PDF thumbnail renderer

class _PdfThumbnail extends StatefulWidget {
  final String url;

  const _PdfThumbnail({required this.url});

  @override
  State<_PdfThumbnail> createState() => _PdfThumbnailState();
}

class _PdfThumbnailState extends State<_PdfThumbnail> {
  Uint8List? _imageBytes;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _render();
  }

  Future<void> _render() async {
    try {
      final response = await http
          .get(Uri.parse(widget.url))
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }
      final bytes = response.bodyBytes;

      PdfDocument doc;
      if (kIsWeb) {
        doc = await PdfDocument.openData(bytes);
      } else {
        final tempFile = File(
            '${Directory.systemTemp.path}/pdf_thumb_${DateTime.now().millisecondsSinceEpoch}.pdf');
        await tempFile.writeAsBytes(bytes);
        doc = await PdfDocument.openFile(tempFile.path);
      }

      final page = await doc.getPage(1);
      final pageImage = await page.render(
        width: 300,
        height: 300,
        format: PdfPageImageFormat.jpeg,
        backgroundColor: '#ffffff',
      );
      await doc.close();

      if (mounted && pageImage?.bytes != null) {
        setState(() => _imageBytes = pageImage!.bytes);
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed || _imageBytes == null) {
      return Container(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: const Center(
          child: Icon(Icons.picture_as_pdf, size: 48, color: Colors.orange),
        ),
      );
    }
    return Image.memory(
      _imageBytes!,
      fit: BoxFit.cover,
      width: double.infinity,
      height: double.infinity,
    );
  }
}
