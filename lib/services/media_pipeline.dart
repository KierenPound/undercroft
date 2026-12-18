import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:pdfx/pdfx.dart';
import 'package:video_compressor_plus/video_compressor_plus.dart';

import 'media_storage_service.dart';

/// Builds the lightweight JPEG previews that ride alongside a stored original,
/// and decides how a picked video is prepared on each platform.
///
/// Everything here works on both web and mobile:
///
/// * Images are resized with the pure-Dart `image` package, so there is no
///   native plugin to guard.
/// * PDFs are rendered from their bytes with `pdfx`, which runs on both.
/// * Videos are the one split: on mobile the clip is compressed on-device and
///   a poster frame is extracted; on web the original bytes go up untouched and
///   the poster is grabbed from the browser instead (see
///   `web_video_poster_web`), so callers fall back to a placeholder only when
///   even that fails.
class MediaPipeline {
  const MediaPipeline();

  /// Widest edge of a generated thumbnail, in pixels.
  static const int thumbnailMaxWidth = 480;

  /// JPEG quality for generated thumbnails.
  static const int thumbnailJpegQuality = 80;

  /// The ceiling for a video uploaded straight from the browser, where there
  /// is no on-device compressor to shrink it first. Web has to fit the picked
  /// clip as it stands, so this is deliberately the same cap every other
  /// upload meets rather than a smaller number of its own: a lower web gate
  /// would refuse a clip that storage would happily have accepted.
  static const int maxWebVideoBytes = MediaStorageService.maxUploadBytes;

  /// [maxWebVideoBytes] in whole megabytes, for copy that quotes the limit.
  static int get maxWebVideoMb => maxWebVideoBytes ~/ (1024 * 1024);

  /// Whether on-device video compression is available. Web uploads the
  /// original bytes directly and never runs the compressor.
  bool get canCompressVideo => !kIsWeb;

  /// Enforces the web video ceiling. Mobile rejects at the shared cap instead,
  /// after compression has had its turn.
  static void validateWebVideoSize(int sizeBytes) {
    if (sizeBytes < 0 || sizeBytes > maxWebVideoBytes) {
      throw ArgumentError.value(
        sizeBytes,
        'sizeBytes',
        'A video uploaded from the browser must be at most $maxWebVideoBytes '
            'bytes ($maxWebVideoMb MB).',
      );
    }
  }

  /// A ~480px-wide JPEG thumbnail of [bytes], or null when the image cannot be
  /// decoded (an unsupported format such as HEIC, or corrupt data). A null
  /// result is not an error: the caller stores no thumbnail and the UI falls
  /// back to a placeholder.
  Uint8List? thumbnailForImage(Uint8List bytes) {
    try {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return null;
      final resized = decoded.width <= thumbnailMaxWidth
          ? decoded
          : img.copyResize(
              decoded,
              width: thumbnailMaxWidth,
              interpolation: img.Interpolation.average,
            );
      return img.encodeJpg(resized, quality: thumbnailJpegQuality);
    } catch (_) {
      return null;
    }
  }

  /// A JPEG thumbnail of page 1 of [bytes], or null on failure.
  ///
  /// `PdfDocument.openData` accepts bytes on both web and mobile, so a single
  /// path serves every platform without writing a temporary file.
  Future<Uint8List?> thumbnailForPdf(Uint8List bytes) async {
    PdfDocument? document;
    try {
      document = await PdfDocument.openData(bytes);
      final page = await document.getPage(1);
      final pageWidth = page.width;
      final pageHeight = page.height;
      final height = pageWidth <= 0
          ? thumbnailMaxWidth.toDouble()
          : (thumbnailMaxWidth * pageHeight / pageWidth);
      final rendered = await page.render(
        width: thumbnailMaxWidth.toDouble(),
        height: height,
        format: PdfPageImageFormat.jpeg,
        backgroundColor: '#ffffff',
      );
      return rendered?.bytes;
    } catch (_) {
      return null;
    } finally {
      await document?.close();
    }
  }

  /// Extracts a single JPEG poster frame from the video at [path].
  ///
  /// Mobile only: web returns null, and the caller shows a placeholder instead.
  /// The plugin writes its output to a temporary file, which is read and then
  /// deleted so nothing is left behind.
  Future<Uint8List?> videoPoster(String path) async {
    if (kIsWeb) return null;
    try {
      final file = await VideoCompress.getFileThumbnail(
        path,
        quality: 85,
        position: -1,
      );
      try {
        return await file.readAsBytes();
      } finally {
        try {
          await file.delete();
        } catch (_) {}
      }
    } catch (_) {
      return null;
    }
  }
}

final mediaPipelineProvider = Provider<MediaPipeline>((ref) {
  return const MediaPipeline();
});
