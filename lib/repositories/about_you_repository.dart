import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/about_you.dart';
import '../models/media_storage_path.dart';
import '../services/estate_service.dart';
import '../services/media_storage_service.dart';

class AboutYouRepository {
  final SupabaseClient _client;
  final MediaStorageService _mediaStorage;

  AboutYouRepository(this._client, this._mediaStorage);

  Future<List<AboutYou>> fetchAll(String estateId) async {
    final data = await _client
        .from('about_you')
        .select()
        .eq('estate_id', estateId)
        .order('created_at', ascending: true);

    final entries = (data as List).map((e) => AboutYou.fromJson(e)).toList();

    for (var i = 0; i < entries.length; i++) {
      var entry = entries[i];

      if (entry.passportStoragePath.isNotEmpty) {
        try {
          entry = entry.copyWith(
            passportDownloadUrl:
                await _mediaStorage.getDownloadUrl(entry.passportStoragePath),
          );
        } catch (_) {}
      }

      if (entry.passportThumbnailPath.isNotEmpty) {
        try {
          entry = entry.copyWith(
            passportThumbnailUrl: await _mediaStorage
                .getDownloadUrl(entry.passportThumbnailPath),
          );
        } catch (_) {}
      }

      if (entry.licenceStoragePath.isNotEmpty) {
        try {
          entry = entry.copyWith(
            licenceDownloadUrl:
                await _mediaStorage.getDownloadUrl(entry.licenceStoragePath),
          );
        } catch (_) {}
      }

      if (entry.licenceThumbnailPath.isNotEmpty) {
        try {
          entry = entry.copyWith(
            licenceThumbnailUrl:
                await _mediaStorage.getDownloadUrl(entry.licenceThumbnailPath),
          );
        } catch (_) {}
      }

      entries[i] = entry;
    }

    return entries;
  }

  Future<AboutYou> insert(AboutYou entry) async {
    final data = await _client
        .from('about_you')
        .insert(entry.toInsertJson())
        .select()
        .single();
    return AboutYou.fromJson(data);
  }

  Future<AboutYou> update(AboutYou entry) async {
    final data = await _client
        .from('about_you')
        .update(entry.toUpdateJson())
        .eq('about_you_id', entry.aboutYouId)
        .select()
        .single();
    return AboutYou.fromJson(data).copyWith(
      passportDownloadUrl: entry.passportDownloadUrl,
      passportThumbnailUrl: entry.passportThumbnailUrl,
      licenceDownloadUrl: entry.licenceDownloadUrl,
      licenceThumbnailUrl: entry.licenceThumbnailUrl,
    );
  }

  /// Removes the record and any scanned images it owns.
  Future<void> delete(AboutYou entry) async {
    await _deleteObjects([
      entry.passportStoragePath,
      entry.licenceStoragePath,
      entry.passportThumbnailPath,
      entry.licenceThumbnailPath,
    ]);
    await _client
        .from('about_you')
        .delete()
        .eq('about_you_id', entry.aboutYouId);
  }

  /// Uploads a replacement scan, and its JPEG preview, into the given slot.
  ///
  /// The row is updated with the new keys *before* the bytes go up, and rolled
  /// back if the upload fails. The previous R2 objects are removed once the new
  /// ones land.
  Future<AboutYou> uploadDocument({
    required AboutYou entry,
    required AboutYouDocument doc,
    required Uint8List bytes,
    required String mimeType,
    Uint8List? thumbnailBytes,
  }) async {
    final previousPath = normalizeMediaStoragePath(entry.storagePathFor(doc));
    final previousThumbnailPath =
        normalizeMediaStoragePath(entry.thumbnailPathFor(doc));
    final token = '${doc.name}_${DateTime.now().millisecondsSinceEpoch}';
    final relativePath = 'originals/${entry.aboutYouId}_$token.jpg';
    final path = '${entry.estateId}/$relativePath';
    final hasThumbnail = thumbnailBytes != null;
    final thumbnailRelativePath = 'thumbs/${entry.aboutYouId}_$token.jpg';
    final thumbnailPath =
        hasThumbnail ? '${entry.estateId}/$thumbnailRelativePath' : '';

    final updated = await update(entry.withDocument(
      doc,
      storagePath: path,
      downloadUrl: '',
      fileSize: bytes.length,
      thumbnailPath: thumbnailPath,
    ));

    final uploadedKeys = <String>[];
    try {
      await _mediaStorage.uploadBytes(
        estateId: entry.estateId,
        relativePath: relativePath,
        contentType: mimeType,
        bytes: bytes,
      );
      uploadedKeys.add(path);
      if (hasThumbnail) {
        await _mediaStorage.uploadBytes(
          estateId: entry.estateId,
          relativePath: thumbnailRelativePath,
          contentType: 'image/jpeg',
          bytes: thumbnailBytes,
        );
        uploadedKeys.add(thumbnailPath);
      }
    } catch (_) {
      if (uploadedKeys.isNotEmpty) {
        try {
          await _mediaStorage.deleteKeys(uploadedKeys);
        } catch (_) {}
      }
      try {
        await update(entry);
      } catch (_) {}
      rethrow;
    }

    if (previousPath.isNotEmpty && previousPath != path) {
      await _deleteObjects([previousPath]);
    }
    if (previousThumbnailPath.isNotEmpty &&
        previousThumbnailPath != thumbnailPath) {
      await _deleteObjects([previousThumbnailPath]);
    }

    var signedUrl = '';
    var signedThumbnailUrl = '';
    try {
      signedUrl = await _mediaStorage.getDownloadUrl(path);
    } catch (_) {}
    if (hasThumbnail) {
      try {
        signedThumbnailUrl = await _mediaStorage.getDownloadUrl(thumbnailPath);
      } catch (_) {}
    }
    return doc == AboutYouDocument.passport
        ? updated.copyWith(
            passportDownloadUrl: signedUrl,
            passportThumbnailUrl: signedThumbnailUrl,
          )
        : updated.copyWith(
            licenceDownloadUrl: signedUrl,
            licenceThumbnailUrl: signedThumbnailUrl,
          );
  }

  /// Clears a document slot and removes the stored objects.
  Future<AboutYou> removeDocument({
    required AboutYou entry,
    required AboutYouDocument doc,
  }) async {
    final path = entry.storagePathFor(doc);
    final thumbnailPath = entry.thumbnailPathFor(doc);
    final updated = await update(entry.withoutDocument(doc));
    await _deleteObjects([path, thumbnailPath]);
    return updated;
  }

  Future<void> _deleteObjects(List<String> paths) async {
    final targets = paths
        .where((path) => path.isNotEmpty && !isLegacySupabaseStoragePath(path))
        .toList();
    if (targets.isEmpty) return;
    try {
      await _mediaStorage.deleteKeys(targets);
    } catch (_) {}
  }
}

final aboutYouRepositoryProvider = Provider<AboutYouRepository>((ref) {
  return AboutYouRepository(
    Supabase.instance.client,
    ref.watch(mediaStorageServiceProvider),
  );
});

final aboutYouListProvider =
    FutureProvider.autoDispose<List<AboutYou>>((ref) async {
  final repo = ref.watch(aboutYouRepositoryProvider);
  final estateId = await ref.watch(estateIdProvider.future);
  if (estateId.isEmpty) return [];
  return repo.fetchAll(estateId);
});
