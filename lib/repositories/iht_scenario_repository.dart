import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/iht_plan.dart';
import '../services/estate_service.dart';

/// Reads and writes the estate's inheritance-tax plan.
///
/// The plan is stored as one JSONB document per estate, exactly as the
/// standalone page stores it in the browser, so the whole document is written
/// on every save. That is deliberate: the form is small, and a whole-document
/// write cannot half-apply a structural change such as removing an owner.
class IhtScenarioRepository {
  final SupabaseClient _client;

  IhtScenarioRepository(this._client);

  /// The saved plan, or a fresh one if the estate has never saved one.
  ///
  /// A fresh plan comes back with no `updatedAt`, which is how the view knows
  /// there is nothing in the database yet.
  Future<IhtPlan> fetchForEstate(String estateId) async {
    final data = await _client
        .from('iht_scenarios')
        .select('plan')
        .eq('estate_id', estateId)
        .limit(1);

    final rows = data as List;
    if (rows.isEmpty) return IhtPlan.fresh();

    final row = rows.first;
    // `plan` is a JSONB column, so PostgREST hands it back already decoded; a
    // legacy or hand-written row could still be a string, and IhtPlan.fromJson
    // treats anything unusable as an empty document.
    return IhtPlan.fromJson(row is Map ? row['plan'] : null);
  }

  /// Writes the whole document, inserting the estate's first row if needed.
  Future<void> save({required String estateId, required IhtPlan plan}) async {
    plan.updatedAt = DateTime.now().toUtc().toIso8601String();
    await _client.from('iht_scenarios').upsert(
      {
        'estate_id': estateId,
        'schema_version': IhtPlan.schemaVersion,
        'plan': plan.toJson(),
        'updated_at': plan.updatedAt,
      },
      onConflict: 'estate_id',
    );
  }
}

final ihtScenarioRepositoryProvider = Provider<IhtScenarioRepository>((ref) {
  return IhtScenarioRepository(Supabase.instance.client);
});

/// The estate's plan, loaded once and then owned by the view while it edits.
final ihtPlanProvider = FutureProvider.autoDispose<IhtPlan>((ref) async {
  final repo = ref.watch(ihtScenarioRepositoryProvider);
  final estateId = await ref.watch(estateIdProvider.future);
  if (estateId.isEmpty) return IhtPlan.fresh();
  return repo.fetchForEstate(estateId);
});
