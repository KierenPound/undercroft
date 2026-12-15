import 'media_storage_path.dart';

/// Which scanned identity document a slot holds.
enum AboutYouDocument { passport, licence }

/// A single estate owner's identity record — the details an executor needs to
/// identify and administer that person's affairs.
///
/// Each estate can hold one record per owner. Alongside the text fields, each
/// record carries R2 object keys for the owner's passport and driving licence.
class AboutYou {
  final String aboutYouId;
  final String estateId;
  final String fullName;
  final String niNumber;
  final String chiNumber;
  final String passportStoragePath;
  final String passportDownloadUrl;
  final int passportFileSize;

  /// R2 keys of the small JPEG previews shown in the document slots, empty when
  /// none could be generated.
  final String passportThumbnailPath;
  final String licenceThumbnailPath;

  /// Signed URLs for the previews, resolved on fetch.
  final String passportThumbnailUrl;
  final String licenceThumbnailUrl;
  final String licenceStoragePath;
  final String licenceDownloadUrl;
  final int licenceFileSize;
  final DateTime createdAt;

  const AboutYou({
    required this.aboutYouId,
    required this.estateId,
    required this.fullName,
    required this.niNumber,
    required this.chiNumber,
    this.passportStoragePath = '',
    this.passportDownloadUrl = '',
    this.passportFileSize = 0,
    this.passportThumbnailPath = '',
    this.passportThumbnailUrl = '',
    this.licenceStoragePath = '',
    this.licenceDownloadUrl = '',
    this.licenceFileSize = 0,
    this.licenceThumbnailPath = '',
    this.licenceThumbnailUrl = '',
    required this.createdAt,
  });

  factory AboutYou.fromJson(Map<String, dynamic> json) {
    final passportPath =
        normalizeMediaStoragePath(json['passport_storage_path'] as String?);
    final licencePath =
        normalizeMediaStoragePath(json['licence_storage_path'] as String?);
    return AboutYou(
      aboutYouId: json['about_you_id'] as String,
      estateId: json['estate_id'] as String,
      fullName: (json['full_name'] as String?) ?? '',
      niNumber: (json['ni_number'] as String?) ?? '',
      chiNumber: (json['chi_number'] as String?) ?? '',
      passportStoragePath: passportPath,
      passportDownloadUrl: '',
      passportFileSize: passportPath.isEmpty
          ? 0
          : (json['passport_file_size'] as num?)?.toInt() ?? 0,
      passportThumbnailPath: normalizeMediaStoragePath(
          json['passport_thumbnail_path'] as String?),
      licenceStoragePath: licencePath,
      licenceDownloadUrl: '',
      licenceFileSize: licencePath.isEmpty
          ? 0
          : (json['licence_file_size'] as num?)?.toInt() ?? 0,
      licenceThumbnailPath: normalizeMediaStoragePath(
          json['licence_thumbnail_path'] as String?),
      createdAt: DateTime.tryParse(json['created_at'] as String? ?? '') ??
          DateTime.now(),
    );
  }

  Map<String, dynamic> toInsertJson() {
    return {
      'estate_id': estateId,
      'full_name': fullName,
      'ni_number': niNumber,
      'chi_number': chiNumber,
    };
  }

  Map<String, dynamic> toUpdateJson() {
    return {
      'full_name': fullName,
      'ni_number': niNumber,
      'chi_number': chiNumber,
      'passport_storage_path': passportStoragePath,
      'passport_download_url': '',
      'passport_file_size': passportFileSize,
      'passport_thumbnail_path': passportThumbnailPath,
      'licence_storage_path': licenceStoragePath,
      'licence_download_url': '',
      'licence_file_size': licenceFileSize,
      'licence_thumbnail_path': licenceThumbnailPath,
    };
  }

  String storagePathFor(AboutYouDocument doc) =>
      doc == AboutYouDocument.passport
          ? passportStoragePath
          : licenceStoragePath;

  int fileSizeFor(AboutYouDocument doc) =>
      doc == AboutYouDocument.passport ? passportFileSize : licenceFileSize;

  String thumbnailPathFor(AboutYouDocument doc) =>
      doc == AboutYouDocument.passport
          ? passportThumbnailPath
          : licenceThumbnailPath;

  String thumbnailUrlFor(AboutYouDocument doc) =>
      doc == AboutYouDocument.passport
          ? passportThumbnailUrl
          : licenceThumbnailUrl;

  bool hasDocument(AboutYouDocument doc) =>
      storagePathFor(doc).isNotEmpty && downloadUrlFor(doc).isNotEmpty;

  String downloadUrlFor(AboutYouDocument doc) =>
      doc == AboutYouDocument.passport
          ? passportDownloadUrl
          : licenceDownloadUrl;

  /// Returns a copy with one document slot replaced (path, URL, size and
  /// preview keys).
  AboutYou withDocument(
    AboutYouDocument doc, {
    required String storagePath,
    required String downloadUrl,
    required int fileSize,
    String thumbnailPath = '',
    String thumbnailUrl = '',
  }) {
    return doc == AboutYouDocument.passport
        ? copyWith(
            passportStoragePath: storagePath,
            passportDownloadUrl: downloadUrl,
            passportFileSize: fileSize,
            passportThumbnailPath: thumbnailPath,
            passportThumbnailUrl: thumbnailUrl,
          )
        : copyWith(
            licenceStoragePath: storagePath,
            licenceDownloadUrl: downloadUrl,
            licenceFileSize: fileSize,
            licenceThumbnailPath: thumbnailPath,
            licenceThumbnailUrl: thumbnailUrl,
          );
  }

  /// Returns a copy with one document slot cleared.
  AboutYou withoutDocument(AboutYouDocument doc) =>
      doc == AboutYouDocument.passport
          ? copyWith(
              passportStoragePath: '',
              passportDownloadUrl: '',
              passportFileSize: 0,
              passportThumbnailPath: '',
              passportThumbnailUrl: '',
            )
          : copyWith(
              licenceStoragePath: '',
              licenceDownloadUrl: '',
              licenceFileSize: 0,
              licenceThumbnailPath: '',
              licenceThumbnailUrl: '',
            );

  AboutYou copyWith({
    String? fullName,
    String? niNumber,
    String? chiNumber,
    String? passportStoragePath,
    String? passportDownloadUrl,
    int? passportFileSize,
    String? passportThumbnailPath,
    String? passportThumbnailUrl,
    String? licenceStoragePath,
    String? licenceDownloadUrl,
    int? licenceFileSize,
    String? licenceThumbnailPath,
    String? licenceThumbnailUrl,
  }) {
    return AboutYou(
      aboutYouId: aboutYouId,
      estateId: estateId,
      fullName: fullName ?? this.fullName,
      niNumber: niNumber ?? this.niNumber,
      chiNumber: chiNumber ?? this.chiNumber,
      passportStoragePath: passportStoragePath ?? this.passportStoragePath,
      passportDownloadUrl: passportDownloadUrl ?? this.passportDownloadUrl,
      passportFileSize: passportFileSize ?? this.passportFileSize,
      passportThumbnailPath:
          passportThumbnailPath ?? this.passportThumbnailPath,
      passportThumbnailUrl: passportThumbnailUrl ?? this.passportThumbnailUrl,
      licenceStoragePath: licenceStoragePath ?? this.licenceStoragePath,
      licenceDownloadUrl: licenceDownloadUrl ?? this.licenceDownloadUrl,
      licenceFileSize: licenceFileSize ?? this.licenceFileSize,
      licenceThumbnailPath: licenceThumbnailPath ?? this.licenceThumbnailPath,
      licenceThumbnailUrl: licenceThumbnailUrl ?? this.licenceThumbnailUrl,
      createdAt: createdAt,
    );
  }
}
