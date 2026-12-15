import 'dart:typed_data';

/// Grabs a poster frame from a picked video clip — the off-web stub.
///
/// Capturing a frame from a video file needs either a browser or a native
/// plugin, and there is no plugin here: the mobile build gets its poster from
/// `MediaPipeline.videoPoster` instead. So away from the web this always
/// reports "no poster", and the caller falls back to a placeholder.
///
/// The real implementation is `web_video_poster_web.dart`; the two are chosen
/// by the conditional import in `my_letter_view.dart`, keyed on
/// `dart.library.js_interop`.
Future<Uint8List?> grabWebVideoPoster(
  Uint8List bytes, {
  String mimeType = 'video/mp4',
  int maxWidth = 480,
  double jpegQuality = 0.8,
}) async =>
    null;
