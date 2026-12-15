import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:pdfx/pdfx.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/attachment.dart';
import '../../repositories/sections_repository.dart';
import '../../services/media_pipeline.dart';
import '../../utils/log.dart';
import '../biometric_lock_gate.dart';

final attachmentsProvider = FutureProvider.autoDispose
    .family<List<Attachment>, String>((ref, sectionId) async {
  final repo = ref.watch(sectionsRepositoryProvider);
  final attachments = await repo.fetchAttachments(sectionId);

  // Hold the result for a few minutes after the last widget stops listening,
  // so returning to a section renders its photo straight away instead of
  // re-running the query and re-showing the placeholder. An upload still
  // refetches immediately: those paths call ref.refresh/invalidate.
  final link = ref.keepAlive();
  final timer = Timer(const Duration(minutes: 5), link.close);
  ref.onDispose(timer.cancel);

  return attachments;
});

class AttachmentsSection extends ConsumerStatefulWidget {
  final String sectionId;
  final String estateId;
  final bool isOwner;

  const AttachmentsSection({
    super.key,
    required this.sectionId,
    required this.estateId,
    required this.isOwner,
  });

  @override
  ConsumerState<AttachmentsSection> createState() => _AttachmentsSectionState();
}

class _AttachmentsSectionState extends ConsumerState<AttachmentsSection> {
  bool _uploading = false;

  static const int _maxAttachmentBytes = SectionsRepository.maxAttachmentBytes;

  void _showTooLarge(String fileName) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '$fileName is over the 150 MB file limit. Choose a smaller file.',
        ),
      ),
    );
  }

  Future<Uint8List> _readPickedFile(PlatformFile file) async {
    if (file.size > _maxAttachmentBytes) {
      throw const _AttachmentTooLargeException();
    }

    final bytes = file.bytes;
    if (bytes != null) {
      if (bytes.length > _maxAttachmentBytes) {
        throw const _AttachmentTooLargeException();
      }
      return bytes;
    }

    final stream = file.readStream;
    if (stream != null) {
      final builder = BytesBuilder(copy: false);
      var totalBytes = 0;
      await for (final chunk in stream) {
        totalBytes += chunk.length;
        if (totalBytes > _maxAttachmentBytes) {
          throw const _AttachmentTooLargeException();
        }
        builder.add(chunk);
      }
      return builder.takeBytes();
    }

    final path = file.path;
    if (path == null) throw StateError('The selected file is unavailable.');
    final source = File(path);
    if (await source.length() > _maxAttachmentBytes) {
      throw const _AttachmentTooLargeException();
    }
    final fileBytes = await source.readAsBytes();
    if (fileBytes.length > _maxAttachmentBytes) {
      throw const _AttachmentTooLargeException();
    }
    return fileBytes;
  }

  Future<void> _pickPhotos() async {
    final picker = ImagePicker();
    final picked = await BiometricLockGate.suppressCoverWhile(
      () => picker.pickMultiImage(
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 80,
      ),
    );
    if (picked.isEmpty) return;

    setState(() => _uploading = true);
    final repo = ref.read(sectionsRepositoryProvider);
    final pipeline = ref.read(mediaPipelineProvider);

    for (final file in picked) {
      try {
        if (await file.length() > _maxAttachmentBytes) {
          _showTooLarge(file.name);
          continue;
        }
        final bytes = await file.readAsBytes();
        if (bytes.length > _maxAttachmentBytes) {
          _showTooLarge(file.name);
          continue;
        }
        final mimeType = file.mimeType ?? 'image/jpeg';
        await repo.uploadAttachment(
          sectionId: widget.sectionId,
          estateId: widget.estateId,
          fileName: file.name,
          type: AttachmentType.photo,
          bytes: bytes,
          mimeType: mimeType,
          thumbnailBytes: pipeline.thumbnailForImage(bytes),
        );
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Failed to upload ${file.name}')),
          );
        }
      }
    }

    ref.invalidate(attachmentsProvider(widget.sectionId));
    if (mounted) setState(() => _uploading = false);
  }

  Future<void> _pickFiles() async {
    final result = await BiometricLockGate.suppressCoverWhile(
      () => FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png', 'heic'],
        withData: false,
        withReadStream: kIsWeb || defaultTargetPlatform != TargetPlatform.macOS,
      ),
    );
    if (result == null || result.files.isEmpty) return;

    setState(() => _uploading = true);
    final repo = ref.read(sectionsRepositoryProvider);
    final pipeline = ref.read(mediaPipelineProvider);

    for (final file in result.files) {
      try {
        final bytes = await _readPickedFile(file);
        final ext = file.extension?.toLowerCase() ?? '';
        final type = ext == 'pdf' ? AttachmentType.pdf : AttachmentType.photo;
        final mime = ext == 'pdf'
            ? 'application/pdf'
            : ext == 'png'
                ? 'image/png'
                : 'image/jpeg';
        final thumbnailBytes = type == AttachmentType.pdf
            ? await pipeline.thumbnailForPdf(bytes)
            : pipeline.thumbnailForImage(bytes);
        await repo.uploadAttachment(
          sectionId: widget.sectionId,
          estateId: widget.estateId,
          fileName: file.name,
          type: type,
          bytes: bytes,
          mimeType: mime,
          thumbnailBytes: thumbnailBytes,
        );
      } on _AttachmentTooLargeException {
        _showTooLarge(file.name);
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Failed to upload ${file.name}')),
          );
        }
      }
    }

    ref.invalidate(attachmentsProvider(widget.sectionId));
    if (mounted) setState(() => _uploading = false);
  }

  Future<void> _openAttachment(Attachment attachment) async {
    if (attachment.downloadUrl.isEmpty) return;
    final uri = Uri.parse(attachment.downloadUrl);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  Future<void> _deleteAttachment(Attachment attachment) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete attachment?'),
        content:
            const Text('This will permanently remove the file from storage.'),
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

    if (confirmed == true) {
      final repo = ref.read(sectionsRepositoryProvider);
      try {
        await repo.deleteAttachment(attachment);
        ref.invalidate(attachmentsProvider(widget.sectionId));
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Failed to delete attachment')),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final asyncAttachments = ref.watch(attachmentsProvider(widget.sectionId));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(10),
              ),
              child:
                  const Icon(Icons.attach_file, color: Colors.orange, size: 20),
            ),
            const SizedBox(width: 10),
            Text(
              'Attachments',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            if (!widget.isOwner) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'Read-only',
                  style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ),
            ],
            const Spacer(),
            if (_uploading)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (widget.isOwner)
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _uploading ? null : _pickPhotos,
                  icon: const Icon(Icons.photo_library),
                  label: const Text('Add Photos'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.blue,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _uploading ? null : _pickFiles,
                  icon: const Icon(Icons.picture_as_pdf),
                  label: const Text('Add PDF'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.orange,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
            ],
          ),
        if (widget.isOwner) const SizedBox(height: 12),
        asyncAttachments.when(
          loading: () => const Center(
              child: Padding(
            padding: EdgeInsets.all(24),
            child: CircularProgressIndicator(),
          )),
          error: (error, _) =>
              Text('Error: $error', style: const TextStyle(color: Colors.red)),
          data: (attachments) {
            if (attachments.isEmpty) {
              return Card(
                margin: EdgeInsets.zero,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: Column(
                      children: [
                        Icon(Icons.attach_file,
                            size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
                        const SizedBox(height: 12),
                        Text(
                          widget.isOwner
                              ? 'Upload photos or PDFs here to store them securely.'
                              : 'Estate Owner hasn\'t uploaded any attachments yet.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }
            return SizedBox(
              height: 238,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: attachments.length,
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (context, index) {
                  return _AttachmentCard(
                    attachment: attachments[index],
                    onTap: () => _openAttachment(attachments[index]),
                    onDelete: widget.isOwner
                        ? () => _deleteAttachment(attachments[index])
                        : null,
                  );
                },
              ),
            );
          },
        ),
      ],
    );
  }
}

class _AttachmentCard extends StatelessWidget {
  final Attachment attachment;
  final VoidCallback onTap;
  final VoidCallback? onDelete;

  const _AttachmentCard({
    required this.attachment,
    required this.onTap,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 140,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            children: [
              GestureDetector(
                onTap: onTap,
                child: Container(
                  width: 140,
                  height: 140,
                  decoration: BoxDecoration(
                    color: attachment.type == AttachmentType.pdf
                        ? Colors.orange.withValues(alpha: 0.15)
                        : Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
                  ),
                  child: attachment.type == AttachmentType.pdf
                      ? _pdfPreview(context)
                      : _photoPreview(context),
                ),
              ),
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    color: attachment.type == AttachmentType.pdf
                        ? Colors.orange
                        : Colors.blue,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    attachment.type == AttachmentType.pdf
                        ? Icons.picture_as_pdf
                        : Icons.photo,
                    color: Colors.white,
                    size: 12,
                  ),
                ),
              ),
              if (onDelete != null)
                Positioned(
                  top: 6,
                  left: 6,
                  child: GestureDetector(
                    onTap: onDelete,
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      decoration: const BoxDecoration(
                        color: Colors.red,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.close,
                          color: Colors.white, size: 14),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 86,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  attachment.fileName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                if (attachment.formattedSize.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    attachment.formattedSize,
                    style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ],
                const SizedBox(height: 2),
                Text(
                  attachment.formattedDate,
                  style: TextStyle(fontSize: 11, color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The stored JPEG preview, falling back to rendering the PDF's first page
  /// on the fly for rows uploaded before previews existed.
  Widget _pdfPreview(BuildContext context) {
    if (attachment.thumbnailUrl.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.network(
          attachment.thumbnailUrl,
          fit: BoxFit.cover,
          width: 140,
          height: 140,
          errorBuilder: (_, __, ___) => _pdfFallback(),
        ),
      );
    }
    if (attachment.downloadUrl.isNotEmpty) {
      return _PdfThumbnail(
        url: attachment.downloadUrl,
        width: 140,
        height: 140,
      );
    }
    return _pdfFallback();
  }

  Widget _pdfFallback() => const Center(
        child: Icon(Icons.picture_as_pdf, size: 48, color: Colors.orange),
      );

  /// The stored JPEG preview for a photo, falling back to the full image and
  /// then a placeholder.
  Widget _photoPreview(BuildContext context) {
    final url = attachment.thumbnailUrl.isNotEmpty
        ? attachment.thumbnailUrl
        : attachment.downloadUrl;
    if (url.isEmpty) return _photoFallback(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Image.network(
        url,
        fit: BoxFit.cover,
        width: 140,
        height: 140,
        errorBuilder: (_, __, ___) => _photoFallback(context),
      ),
    );
  }

  Widget _photoFallback(BuildContext context) => Center(
        child: Icon(Icons.photo,
            size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
      );
}

class _PdfThumbnail extends StatefulWidget {
  final String url;
  final double width;
  final double height;

  const _PdfThumbnail({
    required this.url,
    required this.width,
    required this.height,
  });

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
    logDebug('PDF thumbnail: rendering');
    try {
      final response = await http
          .get(Uri.parse(widget.url))
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }
      final bytes = response.bodyBytes;
      logDebug('PDF thumbnail: downloaded ${bytes.length} bytes');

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
        width: 280,
        height: 400,
        format: PdfPageImageFormat.jpeg,
        backgroundColor: '#ffffff',
      );
      await doc.close();
      logDebug('PDF thumbnail: rendered ${pageImage?.bytes.length} bytes');

      if (mounted && pageImage?.bytes != null) {
        setState(() => _imageBytes = pageImage!.bytes);
      }
    } catch (e) {
      logDebug('PDF thumbnail failed errorType=${e.runtimeType}');
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed || _imageBytes == null) {
      return Container(
        color: Colors.orange.withValues(alpha: 0.15),
        child: const Center(
          child: Icon(Icons.picture_as_pdf, size: 48, color: Colors.orange),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Image.memory(
        _imageBytes!,
        fit: BoxFit.cover,
        width: widget.width,
        height: widget.height,
      ),
    );
  }
}

class _AttachmentTooLargeException implements Exception {
  const _AttachmentTooLargeException();
}
