import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Grabs a poster frame from a picked video clip — the browser implementation.
///
/// Web has no on-device compressor and no filesystem, so the clip's bytes go
/// into a throwaway `<video>` element through a blob URL. Once the first frame
/// has decoded it is drawn to a canvas, scaled down to at most [maxWidth], and
/// encoded as a JPEG: the same shape of preview `MediaPipeline` builds for
/// images, and the same one the mobile build extracts from the clip.
///
/// Returns null on any failure — a codec the browser cannot decode, a frame it
/// never delivers, an empty clip — so the caller stores no thumbnail and the UI
/// shows a placeholder. This is deliberately a "best effort" step: an upload
/// must never fail because its preview could not be made.
Future<Uint8List?> grabWebVideoPoster(
  Uint8List bytes, {
  String mimeType = 'video/mp4',
  int maxWidth = 480,
  double jpegQuality = 0.8,
}) async {
  if (bytes.isEmpty) return null;

  web.HTMLVideoElement? video;
  String? objectUrl;
  try {
    final blob = web.Blob(
      <JSAny>[bytes.toJS].toJS,
      web.BlobPropertyBag(type: mimeType),
    );
    objectUrl = web.URL.createObjectURL(blob);

    video = web.HTMLVideoElement()
      ..src = objectUrl
      ..muted = true
      ..preload = 'auto';

    if (!await _waitForFirstFrame(video)) return null;

    final sourceWidth = video.videoWidth;
    final sourceHeight = video.videoHeight;
    if (sourceWidth <= 0 || sourceHeight <= 0) return null;

    final targetWidth = sourceWidth <= maxWidth ? sourceWidth : maxWidth;
    final targetHeight =
        (targetWidth * sourceHeight / sourceWidth).round().clamp(1, sourceHeight);

    final canvas = web.HTMLCanvasElement()
      ..width = targetWidth
      ..height = targetHeight;
    canvas.context2D.drawImage(
      video,
      0,
      0,
      targetWidth.toDouble(),
      targetHeight.toDouble(),
    );

    return _decodeDataUrl(canvas.toDataUrl('image/jpeg', jpegQuality));
  } catch (_) {
    return null;
  } finally {
    video?.remove();
    if (objectUrl != null) web.URL.revokeObjectURL(objectUrl);
  }
}

/// Resolves true once the first frame is available to draw.
///
/// Waits for `loadeddata` (the first frame decoded) or `error`, whichever comes
/// first, with a wall-clock cap so a stalled clip cannot hang the upload. Some
/// codecs report `loadeddata` but leave the canvas blank until the element is
/// seeked, so a clip is nudged just past zero to force a real frame.
Future<bool> _waitForFirstFrame(web.HTMLVideoElement video) async {
  try {
    await Future.any(<Future<void>>[
      video.onLoadedData.first,
      video.onError.first.then<void>((_) => throw StateError('load failed')),
    ]).timeout(const Duration(seconds: 20));

    final duration = video.duration;
    if (duration.isFinite && duration > 0.2) {
      video.currentTime = 0.1;
      await video.onSeeked.first.timeout(const Duration(seconds: 5));
    }
    return true;
  } catch (_) {
    return false;
  }
}

/// Decodes the base64 payload of an `image/jpeg` data URL into bytes.
Uint8List? _decodeDataUrl(String dataUrl) {
  final comma = dataUrl.indexOf(',');
  if (comma < 0) return null;
  try {
    return base64Decode(dataUrl.substring(comma + 1));
  } catch (_) {
    return null;
  }
}
