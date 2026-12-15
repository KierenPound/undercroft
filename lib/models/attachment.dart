import 'media_storage_path.dart';

enum AttachmentType { photo, pdf, unknown }

const _attachmentMonthAbbreviations = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

class Attachment {
  final String id;
  final String sectionId;
  final String fileName;
  final AttachmentType type;
  final String storagePath;
  final String downloadUrl;

  /// R2 key of the small JPEG preview shown in lists and cards. Empty when no
  /// thumbnail was generated (an unsupported image format), in which case the
  /// UI falls back to the original or a placeholder.
  final String thumbnailPath;

  /// Signed URL for [thumbnailPath], resolved on fetch. Empty when there is no
  /// preview.
  final String thumbnailUrl;
  final int fileSize;
  final DateTime createdAt;

  const Attachment({
    required this.id,
    required this.sectionId,
    required this.fileName,
    required this.type,
    required this.storagePath,
    required this.downloadUrl,
    this.thumbnailPath = '',
    this.thumbnailUrl = '',
    required this.fileSize,
    required this.createdAt,
  });

  factory Attachment.fromJson(Map<String, dynamic> json) {
    final storagePath =
        normalizeMediaStoragePath(json['storage_path'] as String?);
    final thumbnailPath =
        normalizeMediaStoragePath(json['thumbnail_path'] as String?);
    final typeStr = (json['type'] as String? ?? 'unknown').toLowerCase();
    AttachmentType type;
    switch (typeStr) {
      case 'photo':
        type = AttachmentType.photo;
        break;
      case 'pdf':
        type = AttachmentType.pdf;
        break;
      default:
        type = AttachmentType.unknown;
    }

    return Attachment(
      id: json['id'] as String,
      sectionId: json['section_id'] as String,
      fileName: json['file_name'] as String? ?? '',
      type: type,
      storagePath: storagePath,
      downloadUrl: '',
      thumbnailPath: thumbnailPath,
      fileSize: storagePath.isEmpty ? 0 : json['file_size'] as int? ?? 0,
      createdAt: DateTime.tryParse(json['created_at'] as String? ?? '') ??
          DateTime.now(),
    );
  }

  Map<String, dynamic> toInsertJson() {
    return {
      'section_id': sectionId,
      'file_name': fileName,
      'type': type.name,
      'storage_path': storagePath,
      'download_url': '',
      'thumbnail_path': thumbnailPath,
      'file_size': fileSize,
    };
  }

  Attachment copyWith({
    String? id,
    String? sectionId,
    String? fileName,
    AttachmentType? type,
    String? storagePath,
    String? downloadUrl,
    String? thumbnailPath,
    String? thumbnailUrl,
    int? fileSize,
    DateTime? createdAt,
  }) {
    return Attachment(
      id: id ?? this.id,
      sectionId: sectionId ?? this.sectionId,
      fileName: fileName ?? this.fileName,
      type: type ?? this.type,
      storagePath: storagePath ?? this.storagePath,
      downloadUrl: downloadUrl ?? this.downloadUrl,
      thumbnailPath: thumbnailPath ?? this.thumbnailPath,
      thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
      fileSize: fileSize ?? this.fileSize,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  String get formattedSize {
    if (fileSize <= 0) return '';
    const units = ['B', 'KB', 'MB', 'GB'];
    var size = fileSize.toDouble();
    var unitIndex = 0;
    while (size >= 1024 && unitIndex < units.length - 1) {
      size /= 1024;
      unitIndex++;
    }
    return '${size.toStringAsFixed(size >= 10 || unitIndex == 0 ? 0 : 1)} ${units[unitIndex]}';
  }

  String get formattedDate {
    final local = createdAt.toLocal();
    final month = _attachmentMonthAbbreviations[local.month - 1];
    return '${local.day} $month ${local.year}';
  }
}
