import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:chewie/chewie.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_player/video_player.dart';

import '../repositories/sections_repository.dart';
import '../services/estate_service.dart';
import '../services/media_pipeline.dart';
import '../services/video_compression_service.dart';
// Web-only poster capture, kept behind a conditional import so the mobile build
// never pulls in `package:web`. On mobile this resolves to a stub that returns
// null; the real frame grab lives in the browser implementation.
import '../services/web_video_poster_stub.dart'
    if (dart.library.js_interop) '../services/web_video_poster_web.dart';
import '../theme/app_palette.dart';
import 'biometric_lock_gate.dart';

/// "My Letter to You" — a full-page letter the estate owner writes to their
/// family, with an optional "My Video to You" clip underneath.
///
/// The text is stored on the "My Letter to You" section row
/// (`sections.letter_text`) and is only editable by the estate owner; a
/// co-owner/executor sees the same letter read-only. Written in the [Caveat]
/// handwriting font and scrollable inside its own box, since a letter can run
/// to several thousand characters.
///
/// The video is stored in R2 and referenced from the same row.
class MyLetterView extends ConsumerWidget {
  final SectionConfig config;

  /// When true the letter renders without its own [Scaffold]/[AppBar], so the
  /// desktop desk can mount it inside a pane.
  final bool embedded;

  const MyLetterView({
    super.key,
    required this.config,
    this.embedded = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncIsOwner = ref.watch(isOwnerProvider);
    final isOwner = asyncIsOwner.valueOrNull ?? true;
    final asyncSection = ref.watch(sectionByTitleProvider(config));
    final section = asyncSection.valueOrNull;

    // Keep the editor mounted across background refreshes so an in-progress
    // letter is never torn down underneath the caret.
    final Widget letterBody;
    if (section != null) {
      letterBody = _LetterEditor(sectionId: section.id, isOwner: isOwner);
    } else if (asyncSection.hasError) {
      letterBody = Center(
        child: Text(
          'Error: ${asyncSection.error}',
          style: const TextStyle(color: Colors.red),
        ),
      );
    } else {
      letterBody = const Center(child: CircularProgressIndicator());
    }

    final body = Container(
      decoration: BoxDecoration(
        gradient: AppPalette.of(context).backgroundGradient,
      ),
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            // The letter keeps most of the screen, the clip sits below it,
            // and the page scrolls when both do not fit. A fixed fraction
            // rather than a fixed height is what stops the video box from
            // being squeezed off a small phone or lost on a tall tablet.
            final letterHeight =
                math.max(280.0, constraints.maxHeight * 0.55);

            return SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!isOwner) ...[
                    const _ReadOnlyBadge(),
                    const SizedBox(height: 12),
                  ],
                  SizedBox(height: letterHeight, child: letterBody),
                  if (section != null) ...[
                    const SizedBox(height: 20),
                    _VideoToYouSection(
                      sectionId: section.id,
                      isOwner: isOwner,
                    ),
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );

    if (embedded) return body;

    return Scaffold(
      appBar: AppBar(
        title: Text(config.title),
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
                  title: Text(config.title),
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
  }
}

class _ReadOnlyBadge extends StatelessWidget {
  const _ReadOnlyBadge();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(Icons.lock_outline, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
        const SizedBox(width: 6),
        Text(
          'Read-only — only the estate owner can edit this letter.',
          style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _LetterEditor extends ConsumerStatefulWidget {
  final String sectionId;
  final bool isOwner;

  const _LetterEditor({required this.sectionId, required this.isOwner});

  @override
  ConsumerState<_LetterEditor> createState() => _LetterEditorState();
}

class _LetterEditorState extends ConsumerState<_LetterEditor>
    with WidgetsBindingObserver {
  final _letterController = TextEditingController();
  final _letterFocusNode = FocusNode();
  final _scrollController = ScrollController();
  Timer? _saveTimer;
  String _lastSavedLetter = '';
  String? _lastAppliedStoredLetter;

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
    _letterFocusNode.dispose();
    _letterController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), _saveLetter);
  }

  void _flushPendingSave() {
    if (!(_saveTimer?.isActive ?? false)) return;
    _saveTimer?.cancel();
    _saveTimer = null;
    unawaited(_saveLetter());
  }

  Future<void> _saveLetter() async {
    final current = _letterController.text;
    if (current == _lastSavedLetter) return;

    final repo = ref.read(sectionsRepositoryProvider);
    try {
      final section = ref.read(sectionProvider(widget.sectionId)).valueOrNull;
      if (section != null) {
        await repo.updateSection(section.copyWith(letterText: current));
        _lastSavedLetter = current;
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Failed to save letter')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final asyncSection = ref.watch(sectionProvider(widget.sectionId));

    // Adopt whatever is stored the first time it arrives, and again whenever it
    // changes underneath us, without stomping on an in-flight edit. While the
    // field has focus the controller is the source of truth, so re-syncing here
    // would overwrite in-progress typing and jump the cursor.
    final storedLetter = asyncSection.valueOrNull?.letterText ?? '';
    if (_lastAppliedStoredLetter != storedLetter &&
        !_letterFocusNode.hasFocus) {
      _letterController.text = storedLetter;
      _lastSavedLetter = storedLetter;
      _lastAppliedStoredLetter = storedLetter;
    }

    if (asyncSection.isLoading && !asyncSection.hasValue) {
      return const Center(child: CircularProgressIndicator());
    }
    if (asyncSection.hasError && !asyncSection.hasValue) {
      return Center(
        child: Text(
          'Error: ${asyncSection.error}',
          style: const TextStyle(color: Colors.red),
        ),
      );
    }
    return _buildLetterBox();
  }

  Widget _buildLetterBox() {
    return Container(
      decoration: BoxDecoration(
        color: AppPalette.of(context).cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Scrollbar(
        controller: _scrollController,
        thumbVisibility: true,
        child: TextField(
          controller: _letterController,
          focusNode: _letterFocusNode,
          scrollController: _scrollController,
          readOnly: !widget.isOwner,
          maxLines: null,
          minLines: null,
          expands: true,
          textAlignVertical: TextAlignVertical.top,
          keyboardType: TextInputType.multiline,
          textCapitalization: TextCapitalization.sentences,
          onChanged: widget.isOwner ? (_) => _scheduleSave() : null,
          style: TextStyle(
            fontFamily: 'Caveat',
            fontSize: 24,
            height: 1.4,
            color: Theme.of(context).colorScheme.onSurface,
          ),
          decoration: InputDecoration(
            border: InputBorder.none,
            hintText: widget.isOwner
                ? 'Write your letter here...'
                : 'No letter has been written yet.',
            hintStyle: TextStyle(
              fontFamily: 'Caveat',
              fontSize: 24,
              height: 1.4,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// "My Video to You" — an optional short clip stored with the letter.
///
/// The owner can record one with the device camera or pick one already on the
/// device; an executor sees the same clip read-only. Files live in the private
/// `estate-documents` bucket and are played back through a short-lived signed
/// URL, so nothing is publicly reachable.
class _VideoToYouSection extends ConsumerStatefulWidget {
  final String sectionId;
  final bool isOwner;

  const _VideoToYouSection({required this.sectionId, required this.isOwner});

  @override
  ConsumerState<_VideoToYouSection> createState() => _VideoToYouSectionState();
}

class _VideoToYouSectionState extends ConsumerState<_VideoToYouSection> {
  bool _busy = false;

  /// True while a clip is being compressed, which is separate from [_busy]
  /// because it has its own progress and a Cancel button.
  bool _compressing = false;

  /// 0..1 while [_compressing]; 0 means "no reading yet", shown as an
  /// indeterminate bar.
  double _compressProgress = 0;

  /// The run currently compressing, so Cancel can reach it.
  VideoCompressionService? _compressor;

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Picks a clip from the camera or the photo library and stores it.
  ///
  /// A clip over the small threshold is compressed on the device first, so a
  /// longer message can still fit inside the upload limit — what has to fit is
  /// the number of bytes that reach storage, not how long the recording is.
  Future<void> _addVideo(ImageSource source) async {
    final section = ref.read(sectionProvider(widget.sectionId)).valueOrNull;
    if (section == null) return;

    XFile? picked;
    try {
      picked = await BiometricLockGate.suppressCoverWhile(
        () => ImagePicker().pickVideo(
          source: source,
          // A rough ceiling only: size is what actually decides whether a clip
          // fits, and compression gives a long recording a chance.
          maxDuration: const Duration(minutes: 10),
        ),
      );
    } catch (_) {
      _showMessage(
        source == ImageSource.camera
            ? 'Could not open the camera.'
            : 'Could not open your videos.',
      );
      return;
    }
    if (picked == null) return;

    if (kIsWeb) {
      // The browser has no on-device compressor and no filesystem: validate
      // the picked clip against the web ceiling and send the bytes as they
      // are. A poster frame is grabbed here instead, from the bytes already in
      // hand, so a web upload matches the mobile one.
      final Uint8List bytes;
      try {
        bytes = await picked.readAsBytes();
      } catch (_) {
        _showMessage('Could not read that video.');
        return;
      }
      try {
        MediaPipeline.validateWebVideoSize(bytes.length);
      } on ArgumentError {
        _showMessage(
          'That video is over the ${MediaPipeline.maxWebVideoMb} MB limit. '
          'Try a shorter or smaller clip.',
        );
        return;
      }
      final mimeType = _resolveMimeType(picked);
      // Best effort: a null result just means no preview, never a failed save.
      final thumbnail = await grabWebVideoPoster(bytes, mimeType: mimeType);
      if (!mounted) return;
      setState(() => _busy = true);
      try {
        await ref.read(sectionsRepositoryProvider).uploadSectionVideo(
              section: section,
              bytes: bytes,
              mimeType: mimeType,
              fileExtension: _resolveExtension(picked, mimeType),
              thumbnailBytes: thumbnail,
            );
        ref.invalidate(sectionProvider(widget.sectionId));
        _showMessage('Your video has been saved.');
      } catch (_) {
        _showMessage('Sorry, the video could not be saved. Please try again.');
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }

    // Measure on disk rather than by reading the clip into memory: reading a
    // large video just to weigh it would hold the whole thing in RAM for
    // nothing.
    final int pickedSize;
    try {
      pickedSize = await File(picked.path).length();
    } catch (_) {
      _showMessage('Could not read that video.');
      return;
    }
    if (!mounted) return;

    // The picker hands back its own scratch copy: on both iOS and Android the
    // path it returns already sits in the app's cache/tmp directory, never at
    // the user's original location. So this file is ours to delete when we are
    // done, and no second copy is needed.
    final originalPath = picked.path;

    VideoCompressionResult? prepared;
    try {
      final compressor = VideoCompressionService();
      setState(() {
        _compressing = true;
        _compressProgress = 0;
        _compressor = compressor;
      });

      prepared = await compressor.prepare(
        sourcePath: originalPath,
        sourceSizeBytes: pickedSize,
        onProgress: (progress) {
          if (mounted) setState(() => _compressProgress = progress);
        },
      );

      if (!mounted) return;
      setState(() {
        _compressing = false;
        _compressor = null;
      });

      if (prepared.status == VideoCompressionStatus.cancelled) {
        _showMessage('Video not saved.');
        return;
      }

      if (!prepared.canUpload) {
        // The "too long" wording belongs to the service, alongside the rule
        // that produced it.
        _showMessage(
          prepared.failureMessage ??
              'Sorry, the video could not be saved. Please try again.',
        );
        return;
      }

      // Only the file that is actually going up is read into memory.
      final finalFile = XFile(prepared.path);
      final Uint8List bytes;
      try {
        bytes = await finalFile.readAsBytes();
      } catch (_) {
        _showMessage('Could not read that video.');
        return;
      }
      if (!mounted) return;

      final mimeType = _resolveMimeType(finalFile);
      // Grab a poster frame from the file that is going up, while it still
      // exists on disk. Web skipped this branch entirely.
      final thumbnail =
          await ref.read(mediaPipelineProvider).videoPoster(prepared.path);
      if (!mounted) return;

      setState(() => _busy = true);
      try {
        await ref.read(sectionsRepositoryProvider).uploadSectionVideo(
              section: section,
              bytes: bytes,
              mimeType: mimeType,
              fileExtension: _resolveExtension(finalFile, mimeType),
              thumbnailBytes: thumbnail,
            );
        ref.invalidate(sectionProvider(widget.sectionId));
        _showMessage('Your video has been saved.');
      } on ArgumentError {
        _showMessage(
          'That video exceeds the 150 MB limit. Try recording a shorter clip.',
        );
      } catch (_) {
        _showMessage('Sorry, the video could not be saved. Please try again.');
      }
    } finally {
      // Whatever happened — saved, failed, too long or cancelled — the picked
      // copy and any compressed output are of no further use.
      await _deleteQuietly(originalPath);
      final outputPath = prepared?.path;
      if (prepared != null && prepared.compressed && outputPath != null) {
        await _deleteQuietly(outputPath);
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _compressing = false;
          _compressor = null;
        });
      }
    }
  }

  void _cancelCompression() => _compressor?.cancel();

  Future<void> _removeVideo() async {
    final section = ref.read(sectionProvider(widget.sectionId)).valueOrNull;
    if (section == null) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove your video?'),
        content: const Text(
          'This deletes the video for everyone with access to this estate. '
          'It cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep it'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await ref.read(sectionsRepositoryProvider).deleteSectionVideo(section);
      ref.invalidate(sectionProvider(widget.sectionId));
      _showMessage('Video removed.');
    } catch (_) {
      _showMessage('Sorry, the video could not be removed.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final asyncSection = ref.watch(sectionProvider(widget.sectionId));
    final videoPath = asyncSection.valueOrNull?.videoPath ?? '';
    final videoThumbnailPath =
        asyncSection.valueOrNull?.videoThumbnailPath ?? '';
    final hasVideo = videoPath.isNotEmpty;

    return Container(
      decoration: BoxDecoration(
        color: AppPalette.of(context).cardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.videocam_outlined,
                  size: 20, color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(width: 8),
              const Text(
                'My Video to You',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              // A larger square player, centred and capped so it stays easy
              // to see and reach without dominating a desktop window. The
              // note sits directly beneath it at the same width, so the
              // whole block reads as one column.
              final frameWidth = constraints.maxWidth.clamp(0.0, 320.0);
              return Center(
                child: SizedBox(
                  width: frameWidth,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AspectRatio(
                        aspectRatio: 1,
                        child: hasVideo
                            ? _VideoPlayerBox(
                                key: ValueKey(videoPath),
                                storagePath: videoPath,
                                thumbnailPath: videoThumbnailPath,
                              )
                            : const _EmptyVideoBox(),
                      ),
                      const SizedBox(height: 12),
                      const _VideoNote(),
                    ],
                  ),
                ),
              );
            },
          ),
          if (_compressing)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      // 0 means the platform has not reported anything yet;
                      // an indeterminate bar is more honest than a stuck 0%.
                      value: _compressProgress > 0
                          ? _compressProgress.clamp(0.0, 1.0)
                          : null,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Making your video smaller so it fits...',
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.8),
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: _cancelCompression,
                        child: const Text('Cancel'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(),
            ),
          if (widget.isOwner) ...[
            const SizedBox(height: 16),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: _VideoButtons(
                  hasVideo: hasVideo,
                  busy: _busy || _compressing,
                  onRecord: () => _addVideo(ImageSource.camera),
                  onChoose: () => _addVideo(ImageSource.gallery),
                  onRemove: _removeVideo,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The explanatory note beneath the "My Video to You" clip.
///
/// A browser cannot record — `image_picker` has no web camera, and a clip
/// captured by some other tool would be WebM often enough that the native
/// player could not decode it — so the web wording points at the phone app for
/// recording and only offers the pre-recorded file route.
class _VideoNote extends StatelessWidget {
  const _VideoNote();

  @override
  Widget build(BuildContext context) {
    final sizeMb = MediaPipeline.maxWebVideoMb;
    final message = kIsWeb
        ? 'Choose a video from your own computer — up to $sizeMb MB — or '
            'record one with the UnderCroft app on your phone. Either way it '
            'stays private with your estate, so your family can watch it '
            'alongside your letter.'
        : 'Say something in your own voice. Record a short message, or '
            'choose one from this device — it stays private with your '
            'estate, so your family can watch it alongside your letter. '
            'Up to $sizeMb MB; maybe 10 minutes if sitting still.';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.45,
                color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.8),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _VideoButtons extends StatelessWidget {
  final bool hasVideo;
  final bool busy;
  final VoidCallback onRecord;
  final VoidCallback onChoose;
  final VoidCallback onRemove;

  const _VideoButtons({
    required this.hasVideo,
    required this.busy,
    required this.onRecord,
    required this.onChoose,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        // No recorder on web: a browser cannot reach a camera through
        // `image_picker`, and a clip captured by some other tool is often WebM,
        // which the native player cannot decode on the phone. The note points
        // at the mobile app instead, so the browser is offered Choose (and
        // Remove) only.
        if (!kIsWeb) ...[
          Expanded(
            child: _VideoActionButton(
              label: hasVideo ? 'Replace' : 'Record',
              icon: hasVideo ? Icons.refresh_outlined : Icons.videocam_outlined,
              onPressed: busy ? null : onRecord,
            ),
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: _VideoActionButton(
            label: 'Choose',
            icon: Icons.video_library_outlined,
            onPressed: busy ? null : onChoose,
          ),
        ),
        if (hasVideo) ...[
          const SizedBox(width: 8),
          Expanded(
            child: _VideoActionButton(
              label: 'Remove',
              icon: Icons.delete_outline,
              danger: true,
              onPressed: busy ? null : onRemove,
            ),
          ),
        ],
      ],
    );
  }
}

/// One of the "My Video to You" actions. Matches the standard outlined
/// button style used elsewhere (e.g. the Support button in settings) so
/// the row feels native — only the destructive "remove" action is tinted
/// red. Labels are kept short so they render at the default label size
/// instead of being scaled down to fit three across the frame.
class _VideoActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool danger;
  final VoidCallback? onPressed;

  const _VideoActionButton({
    required this.label,
    required this.icon,
    this.danger = false,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final error = Theme.of(context).colorScheme.error;
    return OutlinedButton.icon(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: danger ? error : null,
        side: danger
            ? BorderSide(color: error.withValues(alpha: 0.5))
            : null,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
      icon: Icon(icon, size: 18),
      label: Text(label),
    );
  }
}

class _EmptyVideoBox extends StatelessWidget {
  const _EmptyVideoBox();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.movie_creation_outlined,
                size: 28, color: Theme.of(context).colorScheme.onSurfaceVariant),
            const SizedBox(height: 6),
            Text(
              'No video yet',
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shows a poster frame until the viewer presses play, then plays the clip.
///
/// A stored thumbnail and the video are separate R2 objects, so when a
/// thumbnail exists the (often much larger) video is left alone until it is
/// actually wanted. Clips uploaded before thumbnails existed have none, and
/// those fall back to the player's own opening frame. Keyed by storage path,
/// so replacing the video builds a fresh state.
class _VideoPlayerBox extends ConsumerStatefulWidget {
  final String storagePath;
  final String thumbnailPath;

  const _VideoPlayerBox({
    super.key,
    required this.storagePath,
    this.thumbnailPath = '',
  });

  @override
  ConsumerState<_VideoPlayerBox> createState() => _VideoPlayerBoxState();
}

class _VideoPlayerBoxState extends ConsumerState<_VideoPlayerBox> {
  VideoPlayerController? _videoController;
  ChewieController? _chewieController;

  /// True once play has been pressed; until then only the poster is shown.
  bool _started = false;
  bool _loading = false;
  bool _failed = false;

  String _posterUrl = '';

  /// True once the clip has been loaded and its controller built. Guards
  /// against a second load when the viewer presses play after the fallback
  /// frame has already done the work.
  bool _prepared = false;

  @override
  void initState() {
    super.initState();
    _resolvePoster();
  }

  Future<void> _resolvePoster() async {
    if (widget.thumbnailPath.isEmpty) {
      // Nothing stored to show. Load the clip instead and let the player stand
      // in for the missing still, controls on from the outset so the paused
      // frame carries its own play button.
      await _prepare(showControls: true);
      return;
    }
    try {
      final url = await ref
          .read(sectionsRepositoryProvider)
          .signedVideoUrl(widget.thumbnailPath);
      if (mounted && url.isNotEmpty) setState(() => _posterUrl = url);
    } catch (_) {}
  }

  Future<void> _start() async {
    if (_started) return;
    setState(() {
      _started = true;
      _loading = true;
    });
    await _prepare();
    if (!mounted) return;
    // A null controller is reported by the build below, so clearing the
    // spinner is all that is needed here.
    setState(() => _loading = false);
  }

  /// Loads the clip and builds its controller, without starting playback.
  ///
  /// [showControls] forces the controls on immediately, which is what the
  /// no-thumbnail case needs: there the paused first frame is doing the job of
  /// a poster, so it has to offer a play button of its own. Everywhere else the
  /// controls stay hidden until the pointer arrives on desktop, as before.
  Future<void> _prepare({bool showControls = false}) async {
    if (_prepared) return;
    _prepared = true;
    try {
      final url = await ref
          .read(sectionsRepositoryProvider)
          .signedVideoUrl(widget.storagePath);
      if (!mounted) return;
      if (url.isEmpty) {
        _prepared = false;
        return;
      }

      final videoController =
          VideoPlayerController.networkUrl(Uri.parse(url));
      await videoController.initialize();
      if (!mounted) {
        await videoController.dispose();
        return;
      }
      // Desktop and web users have a mouse, so keep the clip clean by
      // leaving the play/scrub overlay hidden until the pointer is over the
      // video. Touch devices have no hover, so there the controls stay on
      // from the outset.
      final target = defaultTargetPlatform;
      final hasPointer = target == TargetPlatform.macOS ||
          target == TargetPlatform.windows ||
          target == TargetPlatform.linux;

      final chewieController = ChewieController(
        videoPlayerController: videoController,
        autoPlay: false,
        looping: false,
        allowFullScreen: true,
        allowMuting: true,
        showControls: true,
        showControlsOnInitialize: showControls || !hasPointer,
        hideControlsTimer: hasPointer
            ? const Duration(milliseconds: 1200)
            : ChewieController.defaultHideControlsTimer,
        materialProgressColors: ChewieProgressColors(
          playedColor: Colors.white,
          handleColor: Colors.white,
          backgroundColor: Colors.white24,
          bufferedColor: Colors.white54,
        ),
      );
      setState(() {
        _videoController = videoController;
        _chewieController = chewieController;
      });
    } catch (_) {
      // Allow a later play press to try again, and let the poster view fall
      // back to the neutral placeholder in the meantime.
      _prepared = false;
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _chewieController?.dispose();
    _videoController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_started) {
      // With no stored thumbnail the player is its own poster: it sits paused
      // on the clip's opening frame, which is a fairer stand-in for a missing
      // still than a grey box. Pressing play there continues in place rather
      // than swapping widgets, so the clip is never loaded twice.
      final prepared = _chewieController;
      if (widget.thumbnailPath.isEmpty && prepared != null) {
        return _VideoFrame(child: Chewie(controller: prepared));
      }
      return _posterView();
    }

    final controller = _chewieController;

    if (_loading) {
      return const _VideoFrame(
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    if (_failed || controller == null) {
      return const _VideoFrame(
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(8),
            child: Text(
              'This video could not be played on this device.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: Colors.white70),
            ),
          ),
        ),
      );
    }

    return _VideoFrame(child: Chewie(controller: controller));
  }

  /// The poster shown before playback: the stored thumbnail when there is one,
  /// otherwise a neutral movie placeholder, with a play button over the top.
  Widget _posterView() {
    return _VideoFrame(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_posterUrl.isNotEmpty)
            Image.network(
              _posterUrl,
              fit: BoxFit.cover,
              errorBuilder: (_, __, ___) => const _VideoPosterPlaceholder(),
            )
          else
            const _VideoPosterPlaceholder(),
          Positioned.fill(
            child: Material(
              color: Colors.black.withValues(alpha: 0.2),
              child: InkWell(
                onTap: _start,
                child: const Center(
                  child: Icon(
                    Icons.play_circle_fill,
                    size: 56,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shown on the poster frame when there is no stored thumbnail and the clip's
/// own opening frame could not be drawn either — an unreachable object, or a
/// codec the platform cannot decode.
class _VideoPosterPlaceholder extends StatelessWidget {
  const _VideoPosterPlaceholder();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Icon(
        Icons.movie_creation_outlined,
        size: 40,
        color: Colors.white54,
      ),
    );
  }
}

class _VideoFrame extends StatelessWidget {
  final Widget child;

  const _VideoFrame({required this.child});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: ColoredBox(
        color: Colors.black,
        child: SizedBox.expand(child: child),
      ),
    );
  }
}

/// Cleanup must never surface as the failure the user sees, and the file may
/// already be gone.
Future<void> _deleteQuietly(String path) async {
  try {
    await File(path).delete();
  } catch (_) {}
}

/// Normalises whatever the picker reports into a content type the bucket
/// allows. Phone cameras report nothing useful for a recorded clip, so the
/// file extension is the reliable signal.
String _resolveMimeType(XFile file) {
  final extension = _extensionOf(file.path);
  switch (extension) {
    case '.mov':
      return 'video/quicktime';
    case '.3gp':
    case '.3gpp':
      return 'video/3gpp';
    case '.webm':
      return 'video/webm';
    case '.m4v':
    case '.mp4':
      return 'video/mp4';
  }
  final reported = file.mimeType;
  if (reported != null && reported.startsWith('video/')) return reported;
  return 'video/mp4';
}

String _resolveExtension(XFile file, String mimeType) {
  const known = {'.mov', '.3gp', '.3gpp', '.webm', '.m4v', '.mp4'};
  final extension = _extensionOf(file.path);
  if (known.contains(extension)) return extension;
  if (mimeType == 'video/quicktime') return '.mov';
  return '.mp4';
}

String _extensionOf(String path) {
  final name = path.split('/').last;
  final dot = name.lastIndexOf('.');
  if (dot == -1) return '';
  return name.substring(dot).toLowerCase();
}
