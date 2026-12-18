import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/supabase_providers.dart';
import '../models/city.dart';
import '../models/institution.dart';
import '../models/ritual.dart';

/// Cities and rituals are the only tables readable with the anon key, so these
/// two providers are what make the app show something before sign-in.
class ReferenceRepository {
  const ReferenceRepository();

  /// The optional server-side cache contains only public catalogue rows.
  /// Fall back to the existing RLS-protected query if the function is unavailable.
  Future<List<dynamic>?> _cachedCatalog(String kind) async {
    try {
      final response = await supabase.functions.invoke('reference-catalog',
          body: {'kind': kind}).timeout(const Duration(seconds: 4));
      final data = response.data;
      return data is List ? data : null;
    } catch (_) {
      return null;
    }
  }

  Future<List<Ritual>> rituals() async {
    if (!supabaseReady) return const [];
    final cached = await _cachedCatalog('rituals');
    if (cached != null) {
      return cached
          .map((e) => Ritual.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList();
    }
    final res = await supabase
        .from('rituals')
        .select(
          'id, slug, name, name_hi, aliases, bookable, claimable, '
          'typical_duration_minutes, is_multi_day',
        )
        .eq('is_active', true)
        .order('sort_order')
        .order('name');
    return (res as List)
        .map((e) => Ritual.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<List<City>> cities() async {
    if (!supabaseReady) return const [];
    final cached = await _cachedCatalog('cities');
    if (cached != null) {
      return cached
          .map((e) => City.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList();
    }
    final res = await supabase
        .from('cities')
        .select('id, name, state')
        .eq('is_active', true)
        .order('name');
    return (res as List)
        .map((e) => City.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Gurukuls, Veda Pathashalas and Sanskrit universities. Anon-readable for
  /// the same reason cities are: the registration form needs it before the
  /// purohit has a `pandit_profiles` row to be authorised against.
  Future<List<Institution>> institutions() async {
    if (!supabaseReady) return const [];
    final res = await supabase
        .from('institutions')
        .select('id, name, city, state, kind')
        .eq('is_active', true)
        .order('name');
    return (res as List)
        .map((e) => Institution.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }
}

final referenceRepositoryProvider =
    Provider<ReferenceRepository>((ref) => const ReferenceRepository());

/// Revision bumped whenever a shared catalogue row changes.
final referenceCatalogRevisionProvider = StateProvider<int>((ref) => 0);

/// Keep reference data current when an administrator edits the shared
/// catalogue in the browser portal. Postgres Changes is RLS-filtered, and the
/// app still fetches rows through the normal repositories and anon key.
final referenceCatalogRealtimeProvider = Provider<void>((ref) {
  if (!supabaseReady) return;
  final client = supabase;
  void changed(PostgresChangePayload _) {
    ref.read(referenceCatalogRevisionProvider.notifier).state++;
  }
  final channel = client.channel('public-reference-catalog')
    ..onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: 'public',
      table: 'rituals',
      callback: changed,
    )
    ..onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: 'public',
      table: 'cities',
      callback: changed,
    )
    ..onPostgresChanges(
      event: PostgresChangeEvent.all,
      schema: 'public',
      table: 'institutions',
      callback: changed,
    );
  channel.subscribe();
  ref.onDispose(() => client.removeChannel(channel));
});

final ritualsProvider = FutureProvider<List<Ritual>>(
  (ref) {
    ref.watch(referenceCatalogRealtimeProvider);
    ref.watch(referenceCatalogRevisionProvider);
    return ref.watch(referenceRepositoryProvider).rituals();
  },
);

final citiesProvider = FutureProvider<List<City>>(
  (ref) {
    ref.watch(referenceCatalogRealtimeProvider);
    ref.watch(referenceCatalogRevisionProvider);
    return ref.watch(referenceRepositoryProvider).cities();
  },
);

final institutionsProvider = FutureProvider<List<Institution>>(
  (ref) {
    ref.watch(referenceCatalogRealtimeProvider);
    ref.watch(referenceCatalogRevisionProvider);
    return ref.watch(referenceRepositoryProvider).institutions();
  },
);

/// Only the rituals a family can actually post a job for.
final bookableRitualsProvider = FutureProvider<List<Ritual>>((ref) async {
  final all = await ref.watch(ritualsProvider.future);
  return all.where((r) => r.bookable).toList();
});

/// Only the rituals a purohit may list as a specialisation. Vedic Knowledge,
/// Jyotishacharya, Kathavachak and Karmakandi live here but are not bookable.
final claimableRitualsProvider = FutureProvider<List<Ritual>>((ref) async {
  final all = await ref.watch(ritualsProvider.future);
  return all.where((r) => r.claimable).toList();
});
