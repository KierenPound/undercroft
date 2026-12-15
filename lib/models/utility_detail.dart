import 'package:material_ui/material_ui.dart';

import 'media_storage_path.dart';

/// The three utilities shown on the Running the House page.
enum UtilityKind {
  gasMeter(
    'gas_meter',
    'Gas meter',
    Icons.local_fire_department,
    Colors.orange,
  ),
  electricMeter('electric_meter', 'Electric meter', Icons.bolt, Colors.amber),
  stopcock('stopcock', 'Stopcock', Icons.water_drop, Colors.teal);

  const UtilityKind(this.dbValue, this.label, this.icon, this.tint);

  /// Value stored in the `utility_details.kind` column.
  final String dbValue;
  final String label;
  final IconData icon;
  final Color tint;

  static UtilityKind fromDb(String value) => UtilityKind.values.firstWhere(
        (kind) => kind.dbValue == value,
        orElse: () => UtilityKind.gasMeter,
      );
}

/// Where a utility lives and how to read it: a photo of the meter or
/// stopcock, plus the description beside it. One row per [kind] per estate.
class UtilityDetail {
  final String utilityDetailId;
  final String estateId;
  final UtilityKind kind;
  final String notes;
  final String storagePath;

  /// Signed URL for [storagePath], resolved when the row is fetched. Empty
  /// when no photo has been uploaded yet, and never written back to the
  /// database.
  final String imageUrl;

  /// R2 key of the small JPEG preview shown in the card. Empty when no
  /// thumbnail could be generated, in which case the card shows the original.
  final String thumbnailPath;

  /// Signed URL for [thumbnailPath], resolved on fetch. Empty when there is no
  /// preview.
  final String thumbnailUrl;

  final DateTime updatedAt;

  const UtilityDetail({
    required this.utilityDetailId,
    required this.estateId,
    required this.kind,
    required this.notes,
    required this.storagePath,
    this.imageUrl = '',
    this.thumbnailPath = '',
    this.thumbnailUrl = '',
    required this.updatedAt,
  });

  factory UtilityDetail.fromJson(Map<String, dynamic> json) {
    final storagePath =
        normalizeMediaStoragePath(json['storage_path'] as String?);
    return UtilityDetail(
      utilityDetailId: json['utility_detail_id'] as String,
      estateId: json['estate_id'] as String,
      kind: UtilityKind.fromDb((json['kind'] as String?) ?? ''),
      notes: (json['notes'] as String?) ?? '',
      storagePath: storagePath,
      thumbnailPath:
          normalizeMediaStoragePath(json['thumbnail_path'] as String?),
      updatedAt: DateTime.tryParse(json['updated_at'] as String? ?? '') ??
          DateTime.now(),
    );
  }

  Map<String, dynamic> toInsertJson() {
    return {
      'estate_id': estateId,
      'kind': kind.dbValue,
      'notes': notes,
      'storage_path': storagePath,
      'thumbnail_path': thumbnailPath,
    };
  }

  UtilityDetail copyWith({
    String? notes,
    String? storagePath,
    String? imageUrl,
    String? thumbnailPath,
    String? thumbnailUrl,
    DateTime? updatedAt,
  }) {
    return UtilityDetail(
      utilityDetailId: utilityDetailId,
      estateId: estateId,
      kind: kind,
      notes: notes ?? this.notes,
      storagePath: storagePath ?? this.storagePath,
      imageUrl: imageUrl ?? this.imageUrl,
      thumbnailPath: thumbnailPath ?? this.thumbnailPath,
      thumbnailUrl: thumbnailUrl ?? this.thumbnailUrl,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
