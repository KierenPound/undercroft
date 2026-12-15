import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/seed_data.dart';
import '../models/attachment.dart';
import '../models/checklist_item.dart';
import '../models/media_storage_path.dart';
import '../models/prep_section.dart';
import '../services/estate_service.dart';
import '../services/media_storage_service.dart';

String _safeVideoExtension(String value) =>
    RegExp(r'^\.[A-Za-z0-9]{1,8}$').hasMatch(value) ? value : '.mp4';

/// Object extension for an uploaded original: the (already safe) extension on
/// [fileName] when there is one, otherwise one derived from [mimeType].
String _objectExtension(String fileName, String mimeType) {
  final dot = fileName.lastIndexOf('.');
  if (dot >= 0 && dot < fileName.length - 1) {
    final ext = fileName.substring(dot).toLowerCase();
    if (RegExp(r'^\.[a-z0-9]{1,8}$').hasMatch(ext)) return ext;
  }
  switch (mimeType) {
    case 'application/pdf':
      return '.pdf';
    case 'image/png':
      return '.png';
    case 'image/heic':
    case 'image/heif':
      return '.heic';
    default:
      return '.jpg';
  }
}

class SectionsRepository {
  final SupabaseClient _client;
  final MediaStorageService _mediaStorage;

  SectionsRepository(this._client, this._mediaStorage);

  static const int maxAttachmentBytes = 150 * 1024 * 1024;

  Future<PrepSection> getOrCreateSection({
    required String estateId,
    required String title,
    int orderIndex = 0,
    bool isStandard = false,
    String youtubeUrl = '',
  }) async {
    // Older app versions created this section under the plural title. Keep
    // using that row if it exists so its checklist and attached data remain
    // available after the displayed title changes.
    final legacyTitle =
        title == 'Running the House' ? 'Running the Houses' : null;
    final legacyExisting = legacyTitle == null
        ? null
        : await _client
            .from('sections')
            .select()
            .eq('estate_id', estateId)
            .eq('title', legacyTitle)
            .maybeSingle();
    final existing = legacyExisting ??
        await _client
            .from('sections')
            .select()
            .eq('estate_id', estateId)
            .eq('title', title)
            .maybeSingle();

    if (existing != null) {
      final currentYoutube = existing['youtube_url'] as String? ?? '';
      final currentOrder = existing['order_index'] as int? ?? 0;
      // Only fall back to the seed URL while the section has none. Once a URL
      // is stored (including one the owner set via "Song for the page"), it is
      // treated as the source of truth and never overwritten by the defaults.
      final resolvedYoutube =
          currentYoutube.isNotEmpty ? currentYoutube : youtubeUrl;
      if (resolvedYoutube != currentYoutube || currentOrder != orderIndex) {
        // Executors can read sections but not write them (RLS:
        // sections_owner_update), so for them this update matches no rows.
        // Read the result back locally instead of asking PostgREST to coerce
        // the updated row — an empty result set raises
        // "Cannot coerce the result to a single JSON object".
        await _client.from('sections').update({
          'youtube_url': resolvedYoutube,
          'order_index': orderIndex,
        }).eq('id', existing['id']);

        return PrepSection.fromJson({
          ...existing,
          'youtube_url': resolvedYoutube,
          'order_index': orderIndex,
        });
      }
      return PrepSection.fromJson(existing);
    }

    final data = await _client
        .from('sections')
        .insert({
          'estate_id': estateId,
          'title': title,
          'order_index': orderIndex,
          'is_standard': isStandard,
          'youtube_url': youtubeUrl,
          if (title == 'Legal Documents')
            'solicitor_intro': PrepSection.defaultSolicitorIntro,
        })
        .select()
        .single();

    return PrepSection.fromJson(data);
  }

  Future<PrepSection> updateSection(PrepSection section) async {
    final data = await _client
        .from('sections')
        .update(section.toUpdateJson())
        .eq('id', section.id)
        .select()
        .single();
    return PrepSection.fromJson(data);
  }

  /// Updates only the section's YouTube URL. Used by "Song for the page" so a
  /// single field can be replaced without touching the rest of the row.
  Future<void> updateYoutubeUrl({
    required String sectionId,
    required String youtubeUrl,
  }) async {
    await _client
        .from('sections')
        .update({'youtube_url': youtubeUrl}).eq('id', sectionId);
  }

  /// Updates only the shared solicitor note, used in both Legal Documents and
  /// Confirmation so either editor can change the same text.
  Future<void> updateSolicitorIntro({
    required String sectionId,
    required String solicitorIntro,
  }) async {
    await _client.from('sections').update({
      'solicitor_intro': solicitorIntro,
      'updated_at': DateTime.now().toIso8601String(),
    }).eq('id', sectionId);
  }

  Future<PrepSection> fetchSection(String sectionId) async {
    final data =
        await _client.from('sections').select().eq('id', sectionId).single();
    return PrepSection.fromJson(data);
  }

  Future<List<ChecklistItem>> fetchChecklistItems(String sectionId) async {
    final data = await _client
        .from('checklist_items')
        .select()
        .eq('section_id', sectionId)
        .order('order_index', ascending: true);

    return (data as List).map((e) => ChecklistItem.fromJson(e)).toList();
  }

  Future<ChecklistItem> addChecklistItem({
    required String sectionId,
    required String text,
    required int orderIndex,
  }) async {
    final data = await _client
        .from('checklist_items')
        .insert({
          'section_id': sectionId,
          'text': text,
          'is_completed': false,
          'order_index': orderIndex,
        })
        .select()
        .single();
    return ChecklistItem.fromJson(data);
  }

  Future<ChecklistItem> updateChecklistItem(ChecklistItem item) async {
    final data = await _client
        .from('checklist_items')
        .update(item.toUpdateJson())
        .eq('id', item.id)
        .select()
        .single();
    return ChecklistItem.fromJson(data);
  }

  Future<void> deleteChecklistItem(String id) async {
    await _client.from('checklist_items').delete().eq('id', id);
  }

  Future<List<Attachment>> fetchAttachments(String sectionId) async {
    final data = await _client
        .from('attachments')
        .select()
        .eq('section_id', sectionId)
        .order('created_at', ascending: true);

    final attachments = (data as List)
        .map((e) => Attachment.fromJson(e))
        .where((attachment) => attachment.storagePath.isNotEmpty)
        .toList();

    for (var i = 0; i < attachments.length; i++) {
      final a = attachments[i];
      try {
        var thumbnailUrl = '';
        if (a.thumbnailPath.isNotEmpty) {
          try {
            thumbnailUrl = await _mediaStorage.getDownloadUrl(a.thumbnailPath);
          } catch (_) {}
        }
        attachments[i] = a.copyWith(
          downloadUrl: await _mediaStorage.getDownloadUrl(a.storagePath),
          thumbnailUrl: thumbnailUrl,
        );
      } catch (_) {}
    }

    return attachments;
  }

  Future<Attachment> uploadAttachment({
    required String sectionId,
    required String estateId,
    required String fileName,
    required AttachmentType type,
    required Uint8List bytes,
    required String mimeType,
    Uint8List? thumbnailBytes,
  }) async {
    if (bytes.length > maxAttachmentBytes) {
      throw ArgumentError('Attachment exceeds the maximum file size.');
    }

    // Record the row first so we have an id to name the objects after, and
    // remove it again if any upload fails.
    final data = await _client
        .from('attachments')
        .insert({
          'section_id': sectionId,
          'file_name': fileName,
          'type': type.name,
          'storage_path': '',
          'download_url': '',
          'thumbnail_path': '',
          'file_size': bytes.length,
        })
        .select()
        .single();

    final id = data['id'] as String;
    final extension = _objectExtension(fileName, mimeType);
    // Originals go under `originals/`, previews under `thumbs/`; both sit
    // under the estate prefix so access control and estate-wide deletes keep
    // working.
    final originalRelativePath = 'originals/$id$extension';
    final thumbnailRelativePath = 'thumbs/$id.jpg';

    final uploadedKeys = <String>[];
    try {
      final originalKey = await _mediaStorage.uploadBytes(
        estateId: estateId,
        relativePath: originalRelativePath,
        contentType: mimeType,
        bytes: bytes,
      );
      uploadedKeys.add(originalKey);

      var thumbnailKey = '';
      if (thumbnailBytes != null) {
        thumbnailKey = await _mediaStorage.uploadBytes(
          estateId: estateId,
          relativePath: thumbnailRelativePath,
          contentType: 'image/jpeg',
          bytes: thumbnailBytes,
        );
        uploadedKeys.add(thumbnailKey);
      }

      await _client.from('attachments').update({
        'storage_path': originalKey,
        'thumbnail_path': thumbnailKey,
      }).eq('id', id);

      var downloadUrl = '';
      var thumbnailUrl = '';
      try {
        downloadUrl = await _mediaStorage.getDownloadUrl(originalKey);
      } catch (_) {}
      if (thumbnailKey.isNotEmpty) {
        try {
          thumbnailUrl = await _mediaStorage.getDownloadUrl(thumbnailKey);
        } catch (_) {}
      }

      return Attachment.fromJson({
        ...data,
        'storage_path': originalKey,
        'thumbnail_path': thumbnailKey,
      }).copyWith(downloadUrl: downloadUrl, thumbnailUrl: thumbnailUrl);
    } catch (_) {
      if (uploadedKeys.isNotEmpty) {
        try {
          await _mediaStorage.deleteKeys(uploadedKeys);
        } catch (_) {}
      }
      try {
        await _client.from('attachments').delete().eq('id', id);
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> deleteAttachment(Attachment attachment) async {
    final keys = <String>[
      if (attachment.storagePath.isNotEmpty &&
          !isLegacySupabaseStoragePath(attachment.storagePath))
        attachment.storagePath,
      if (attachment.thumbnailPath.isNotEmpty &&
          !isLegacySupabaseStoragePath(attachment.thumbnailPath))
        attachment.thumbnailPath,
    ];
    if (keys.isNotEmpty) {
      try {
        await _mediaStorage.deleteKeys(keys);
      } catch (_) {}
    }
    await _client.from('attachments').delete().eq('id', attachment.id);
  }

  static const int maxVideoBytes = 150 * 1024 * 1024;

  /// Uploads the "My Video to You" clip — and, on mobile, its poster frame —
  /// then points the section row at both.
  ///
  /// The row is moved to the new R2 keys before upload, then restored if the
  /// upload fails. On success the superseded R2 objects are deleted.
  Future<PrepSection> uploadSectionVideo({
    required PrepSection section,
    required Uint8List bytes,
    required String mimeType,
    required String fileExtension,
    Uint8List? thumbnailBytes,
  }) async {
    final token =
        'video_${section.id}_${DateTime.now().millisecondsSinceEpoch}';
    final relativePath = 'originals/$token${_safeVideoExtension(fileExtension)}';
    final path = '${section.estateId}/$relativePath';
    final hasThumbnail = thumbnailBytes != null;
    final thumbnailRelativePath = 'thumbs/$token.jpg';
    final thumbnailPath =
        hasThumbnail ? '${section.estateId}/$thumbnailRelativePath' : '';

    final previousPath = normalizeMediaStoragePath(section.videoPath);
    final previousThumbnailPath =
        normalizeMediaStoragePath(section.videoThumbnailPath);

    await _client.from('sections').update({
      'video_path': path,
      'video_mime': mimeType,
      'video_size_bytes': bytes.length,
      'video_thumbnail_path': thumbnailPath,
      'updated_at': DateTime.now().toIso8601String(),
    }).eq('id', section.id);

    final uploadedKeys = <String>[];
    try {
      await _mediaStorage.uploadBytes(
        estateId: section.estateId,
        relativePath: relativePath,
        contentType: mimeType,
        bytes: bytes,
      );
      uploadedKeys.add(path);
      if (hasThumbnail) {
        await _mediaStorage.uploadBytes(
          estateId: section.estateId,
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
        await _client.from('sections').update({
          'video_path': previousPath,
          'video_mime': section.videoMime,
          'video_size_bytes': section.videoSizeBytes,
          'video_thumbnail_path': previousThumbnailPath,
        }).eq('id', section.id);
      } catch (_) {}
      rethrow;
    }

    final stale = <String>[
      if (previousPath.isNotEmpty && previousPath != path) previousPath,
      if (previousThumbnailPath.isNotEmpty &&
          previousThumbnailPath != thumbnailPath)
        previousThumbnailPath,
    ];
    if (stale.isNotEmpty) {
      try {
        await _mediaStorage.deleteKeys(stale);
      } catch (_) {}
    }

    return section.copyWith(
      videoPath: path,
      videoMime: mimeType,
      videoSizeBytes: bytes.length,
      videoThumbnailPath: thumbnailPath,
    );
  }

  /// Clears the "My Video to You" clip and removes the underlying objects.
  Future<PrepSection> deleteSectionVideo(PrepSection section) async {
    final path = section.videoPath;
    final thumbnailPath = section.videoThumbnailPath;

    await _client.from('sections').update({
      'video_path': '',
      'video_mime': '',
      'video_size_bytes': 0,
      'video_thumbnail_path': '',
      'updated_at': DateTime.now().toIso8601String(),
    }).eq('id', section.id);

    final keys = <String>[
      if (path.isNotEmpty && !isLegacySupabaseStoragePath(path)) path,
      if (thumbnailPath.isNotEmpty &&
          !isLegacySupabaseStoragePath(thumbnailPath))
        thumbnailPath,
    ];
    if (keys.isNotEmpty) {
      try {
        await _mediaStorage.deleteKeys(keys);
      } catch (_) {}
    }

    return section.copyWith(
      videoPath: '',
      videoMime: '',
      videoSizeBytes: 0,
      videoThumbnailPath: '',
    );
  }

  /// Resolves a signed URL for the section clip, or returns empty when absent.
  Future<String> signedVideoUrl(String storagePath) async {
    if (storagePath.isEmpty) return '';
    if (isLegacySupabaseStoragePath(storagePath)) return '';
    return _mediaStorage.getDownloadUrl(storagePath);
  }

  /// Seeds a freshly created estate with the default sections and their
  /// starter checklist items.
  ///
  /// Safe to call multiple times — a section's checklist items are only
  /// inserted if that section currently has none, so existing user data is
  /// never overwritten.
  Future<void> seedDefaults(String estateId) async {
    for (final section in defaultSections) {
      final created = await getOrCreateSection(
        estateId: estateId,
        title: section.title,
        orderIndex: section.orderIndex,
        isStandard: true,
        youtubeUrl: section.youtubeUrl,
      );

      final existing = await fetchChecklistItems(created.id);
      if (existing.isNotEmpty) continue;

      for (var i = 0; i < section.checklistItems.length; i++) {
        await addChecklistItem(
          sectionId: created.id,
          text: section.checklistItems[i],
          orderIndex: i,
        );
      }
    }
  }
}

final sectionsRepositoryProvider = Provider<SectionsRepository>((ref) {
  return SectionsRepository(
    Supabase.instance.client,
    ref.watch(mediaStorageServiceProvider),
  );
});

final sectionProvider = FutureProvider.autoDispose
    .family<PrepSection, String>((ref, sectionId) async {
  final repo = ref.watch(sectionsRepositoryProvider);
  return repo.fetchSection(sectionId);
});

final wtnSectionProvider = FutureProvider.autoDispose
    .family<PrepSection, String>((ref, estateId) async {
  final repo = ref.watch(sectionsRepositoryProvider);
  return repo.getOrCreateSection(
    estateId: estateId,
    title: 'Who to Notify',
    orderIndex: 3,
    isStandard: true,
    youtubeUrl: 'https://www.youtube.com/watch?v=tuyBCSYTs5A',
  );
});

class SectionConfig {
  final String title;
  final int orderIndex;
  final String youtubeUrl;

  /// Plain-language explanation of what the page is for, shown in a dialog
  /// when the info icon in the app bar is tapped. Empty means no icon.
  final String infoText;

  const SectionConfig({
    required this.title,
    required this.orderIndex,
    this.youtubeUrl = '',
    this.infoText = '',
  });
}

/// All known sections with their configs. Used both by the home dashboard
/// grid and by the `/section/:title` route so the section can be looked up
/// by title (survives browser refreshes, unlike `go_router`'s `extra`).
const List<SectionConfig> allSectionConfigs = [
  SectionConfig(
    title: 'Readiness',
    orderIndex: -1,
    youtubeUrl: 'https://www.youtube.com/watch?v=2EsOpBYC3-M',
    infoText: 'This page shows how ready your estate is for someone else to '
        'step in, based on who you have invited and who has accepted. It is '
        'only visible to owners.',
  ),
  SectionConfig(
    title: 'My Letter to You',
    orderIndex: 0,
    infoText: 'This page is for your personal letter to the people you leave '
        'behind. It can be as short or as long as you like, and it is simply '
        'a space for your own words. You can also record a short video.',
  ),
  SectionConfig(
    title: 'What to Do First',
    orderIndex: 1,
    youtubeUrl: 'https://www.youtube.com/watch?v=b4ZypVnbYHM',
    infoText: 'This page is just about all the things you need to do first. '
        "There isn't any immediate rush other than registering the death and "
        'looking after any pets. Take your time and stay calm',
  ),
  SectionConfig(
    title: 'Legal Documents',
    orderIndex: 2,
    youtubeUrl: 'https://www.youtube.com/watch?v=xaqNFoTvRBs',
    infoText: 'This page is for the important legal paperwork people may need '
        'to find after your death, such as wills, insurance, pensions and '
        'anything else official. The aim is simply to make those documents '
        'easier to locate.',
  ),
  SectionConfig(
    title: 'Who to Notify',
    orderIndex: 3,
    youtubeUrl: 'https://www.youtube.com/watch?v=tuyBCSYTs5A',
    infoText: 'This page is for the people and organisations that may need '
        'to be contacted after your death. It helps gather everything in one '
        'place so nobody has to search around at an already difficult time.',
  ),
  SectionConfig(
    title: 'Running the House',
    orderIndex: 4,
    youtubeUrl: 'https://www.youtube.com/watch?v=jqpAgMxhx30',
    infoText: 'This page is about the practical day to day running of the '
        'house or houses, including utilities, tradespeople and anything '
        'someone may need to keep things going. It is there to make the '
        'household side feel more manageable.',
  ),
  SectionConfig(
    title: 'Funeral Arrangements',
    orderIndex: 5,
    youtubeUrl: 'https://www.youtube.com/watch?v=02T6xLNXEE0',
    infoText: 'This page is for your wishes and thoughts about your funeral. '
        'It helps the people around you understand what you would have wanted, '
        'without them having to guess.',
  ),
  SectionConfig(
    title: 'Cars',
    orderIndex: 6,
    youtubeUrl: 'https://www.youtube.com/watch?v=rbgiJu7YFvo',
    infoText: 'This page is about transferring ownership of any cars, vans '
        'or other vehicles in the event you want to keep them, drive them or '
        'sell them.',
  ),
  SectionConfig(
    title: 'Confirmation',
    orderIndex: 7,
    youtubeUrl: 'https://www.youtube.com/watch?v=lHzhH_tJ7ak',
    infoText: 'This page is for the executors and is the final list of steps '
        'to finish the transfer of the estate to the beneficiaries in the '
        'will.',
  ),
  SectionConfig(
    title: 'My Songs',
    orderIndex: 8,
    infoText: 'This page is for the music that matters to you. It gives you '
        'one place to keep the songs you would want remembered, played or '
        'passed on.',
  ),
];

SectionConfig? sectionConfigByTitle(String title) =>
    allSectionConfigs.where((c) => c.title == title).firstOrNull;

final sectionByTitleProvider = FutureProvider.autoDispose
    .family<PrepSection, SectionConfig>((ref, config) async {
  final estateId = await ref.watch(estateIdProvider.future);
  if (estateId.isEmpty) {
    throw Exception('No estate found');
  }
  final repo = ref.watch(sectionsRepositoryProvider);
  return repo.getOrCreateSection(
    estateId: estateId,
    title: config.title,
    orderIndex: config.orderIndex,
    isStandard: true,
    youtubeUrl: config.youtubeUrl,
  );
});
