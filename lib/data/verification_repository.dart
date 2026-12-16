import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/supabase_providers.dart';
import '../models/kyc_document.dart';
import '../models/verification.dart';

/// Everything the purohit-registration flow and the admin verification queue
/// need.
///
/// Two hard rules are encoded here, both enforced in the database as well:
///   1. `pandit_profiles.status` is NEVER written by a purohit. The
///      `guard_pandit_status()` trigger raises if a non-admin changes it, so
///      the client simply omits the column.
///   2. `verification_events` is admin-insert-only (`ve_insert` RLS policy), so
///      only [decide] writes to it. A purohit submitting proof does not, and
///      must not, log an event.
class VerificationRepository {
  const VerificationRepository();

  static const _caseColumns =
      'id, status, dob, bio, experience_years, base_fee, service_radius_km, '
      'languages, is_available, created_at, '
      'profiles(full_name, avatar_url), '
      'cities(name, state), '
      'certificates(id, kind, institution, issued_on, storage_provider, storage_path, evidence_type), '
      'guru_references(id, guru_name, guru_phone, gurukul_name, years_studied, notes), '
      'kyc_documents(id, doc_role, doc_type, storage_provider, storage_path, mime_type, size_bytes, created_at)';
  static const _notesColumn =
      ', kyc_review_notes(id, reviewer_id, note, created_at)';
  static const _interviewColumns =
      ', kyc_interviews(status, reviewer_id, id_type, created_at, consent_at, completed_at, '
      'kyc_interview_captures(category, label, storage_path))';

  // ------------------------------------------------------------- purohit side

  /// Creates or updates the caller's `pandit_profiles` row.
  ///
  /// The existence of this row is what flips the app into purohit mode and what
  /// the `jobs_read` policy tests — so this single upsert IS the registration.
  Future<void> registerAsPurohit({
    required String fullName,
    int? cityId,

    /// Postgres `date` rejects a full ISO timestamp with an offset, so this is
    /// serialised as `yyyy-MM-dd` below - the same trick `jobs_repository`
    /// uses for `ceremony_date`.
    DateTime? dob,
    String? bio,
    int? experienceYears,
    int? serviceRadiusKm,
    double? baseFee,
    List<String> languages = const [],
  }) async {
    if (!supabaseReady) return;
    final uid = currentUserId;
    if (uid == null) throw StateError('Not signed in.');

    await supabase.from('profiles').upsert({
      'id': uid,
      'full_name': fullName.trim(),
      if (cityId != null) 'city_id': cityId,
    });

    await supabase.from('pandit_profiles').upsert({
      'id': uid,
      if (cityId != null) 'city_id': cityId,
      if (dob != null) 'dob': dob.toIso8601String().split('T').first,
      if ((bio ?? '').trim().isNotEmpty) 'bio': bio!.trim(),
      if (experienceYears != null) 'experience_years': experienceYears,
      if (serviceRadiusKm != null) 'service_radius_km': serviceRadiusKm,
      if (baseFee != null) 'base_fee': baseFee,
      'languages': languages,
      // 'status' is deliberately absent. See the class doc.
    });
  }

  /// Replaces the purohit's specialisation list. Delete-then-insert keeps the
  /// `(pandit_id, ritual_id)` unique constraint happy without upsert gymnastics.
  Future<void> setSpecialisations(List<int> ritualIds) async {
    if (!supabaseReady) return;
    final uid = currentUserId;
    if (uid == null) throw StateError('Not signed in.');

    await supabase.from('pandit_rituals').delete().eq('pandit_id', uid);
    if (ritualIds.isEmpty) return;
    await supabase.from('pandit_rituals').insert([
      for (final id in ritualIds) {'pandit_id': uid, 'ritual_id': id},
    ]);
  }

  /// Path 1 of 2. `storage_path` is NOT NULL in the schema, so an unsupplied
  /// document is recorded honestly as a pending upload rather than a fake path.
  Future<void> addCertificate({
    required String institution,
    String kind = 'gurukul',
    String evidenceType = 'certificate',
    DateTime? issuedOn,
    String? documentUrl,

    /// Object key in the private `verification-docs` bucket. When present it
    /// wins over [documentUrl]: our own copy cannot be revoked or edited by
    /// the purohit after an admin has looked at it.
    String? storagePath,
  }) async {
    if (!supabaseReady) return;
    final uid = currentUserId;
    if (uid == null) throw StateError('Not signed in.');

    // The UI now requires a link, but keep the 'pending' branch: an admin
    // adding a paper certificate on someone's behalf has no URL to give.
    final url = (documentUrl ?? '').trim();
    final path = (storagePath ?? '').trim();

    final String provider;
    final String location;
    if (path.isNotEmpty) {
      provider = 'supabase';
      location = path;
    } else if (url.isNotEmpty) {
      provider = 'external_link';
      location = url;
    } else {
      provider = 'pending';
      location = 'pending-upload';
    }

    await supabase.from('certificates').insert({
      'pandit_id': uid,
      'kind': kind,
      'evidence_type': evidenceType,
      'institution': institution.trim(),
      if (issuedOn != null)
        'issued_on': issuedOn.toIso8601String().split('T').first,
      'storage_provider': provider,
      'storage_path': location,
    });
  }

  /// Path 2 of 2, for purohits trained outside a formal Gurukul.
  Future<void> addGuruReference({
    required String guruName,

    /// Required since `0005_guru_phone_required.sql`. The column is NOT NULL
    /// with an 8-20 character CHECK, so an empty string is rejected by
    /// Postgres, not silently dropped as it used to be.
    required String guruPhone,
    String? gurukulName,
    int? yearsStudied,
    String? notes,
  }) async {
    if (!supabaseReady) return;
    final uid = currentUserId;
    if (uid == null) throw StateError('Not signed in.');

    await supabase.from('guru_references').insert({
      'pandit_id': uid,
      'guru_name': guruName.trim(),
      'guru_phone': guruPhone.trim(),
      if ((gurukulName ?? '').trim().isNotEmpty)
        'gurukul_name': gurukulName!.trim(),
      if (yearsStudied != null) 'years_studied': yearsStudied,
      if ((notes ?? '').trim().isNotEmpty) 'notes': notes!.trim(),
    });
  }

  /// Upsert, not insert: `kyc_documents_one_per_role` allows exactly one live
  /// document per role, so re-submitting a clearer photo replaces the old row
  /// instead of leaving an admin to guess which scan is current.
  Future<void> upsertKycDocument({
    required KycRole role,
    required String docType,
    required String storagePath,
    String? mimeType,
    int? sizeBytes,
  }) async {
    if (!supabaseReady) return;
    final uid = currentUserId;
    if (uid == null) throw StateError('Not signed in.');

    await supabase.from('kyc_documents').upsert({
      'pandit_id': uid,
      'doc_role': role.code,
      'doc_type': docType,
      'storage_provider': 'supabase',
      'storage_path': storagePath,
      if (mimeType != null) 'mime_type': mimeType,
      if (sizeBytes != null) 'size_bytes': sizeBytes,
    }, onConflict: 'pandit_id,doc_role');
  }

  Future<List<KycDocument>> myKycDocuments() async {
    if (!supabaseReady) return const [];
    final uid = currentUserId;
    if (uid == null) return const [];
    final res = await supabase
        .from('kyc_documents')
        .select('id, doc_role, doc_type, storage_provider, storage_path, '
            'mime_type, size_bytes, created_at')
        .eq('pandit_id', uid)
        .order('created_at');
    return (res as List)
        .map((e) => KycDocument.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<List<Certificate>> myCertificates() async {
    if (!supabaseReady) return const [];
    final uid = currentUserId;
    if (uid == null) return const [];
    final res = await supabase
        .from('certificates')
        .select(
            'id, kind, institution, issued_on, storage_provider, storage_path, evidence_type')
        .eq('pandit_id', uid)
        .order('created_at');
    return (res as List)
        .map((e) => Certificate.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<List<GuruReference>> myGuruReferences() async {
    if (!supabaseReady) return const [];
    final uid = currentUserId;
    if (uid == null) return const [];
    final res = await supabase
        .from('guru_references')
        .select('id, guru_name, guru_phone, gurukul_name, years_studied, notes')
        .eq('pandit_id', uid)
        .order('created_at');
    return (res as List)
        .map((e) => GuruReference.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  // --------------------------------------------------------------- admin side

  /// The verification queue. Readable only because `pandit_public_read`,
  /// `certs_owner` and `guru_owner` all carry an `is_admin()` escape hatch —
  /// a non-admin calling this gets their own row back at most, never an error.
  Future<List<VerificationCase>> queue(
      {String status = 'pending',
      int page = 0,
      String search = '',
      String sort = 'newest'}) async {
    if (!supabaseReady) return const [];
    final term = search.trim();
    final select = term.isEmpty
        ? '$_caseColumns$_interviewColumns$_notesColumn'
        : 'id, status, dob, bio, experience_years, base_fee, service_radius_km, languages, is_available, created_at, '
            'profiles!inner(full_name, avatar_url), cities(name, state), '
            'certificates(id, kind, institution, issued_on, storage_provider, storage_path, evidence_type), '
            'guru_references(id, guru_name, guru_phone, gurukul_name, years_studied, notes), '
            'kyc_documents(id, doc_role, doc_type, storage_provider, storage_path, mime_type, size_bytes, created_at)$_interviewColumns$_notesColumn';
    dynamic query =
        supabase.from('pandit_profiles').select(select).eq('status', status);
    if (term.isNotEmpty) query = query.ilike('profiles.full_name', '%$term%');
    query = sort == 'name'
        ? query.order('full_name', referencedTable: 'profiles')
        : query.order('created_at', ascending: sort == 'oldest');
    query = query.range(page * 50, page * 50 + 49);
    final res = await query;
    return (res as List)
        .map((e) =>
            VerificationCase.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Moves a purohit through pending -> under_review -> approved | rejected and
  /// appends the transition to the immutable audit log. The status update runs
  /// first: if it is rejected by the trigger, no orphan event is written.
  Future<void> decide({
    required String panditId,
    required String fromStatus,
    required String toStatus,
    String? reason,
  }) async {
    if (!supabaseReady) return;

    await supabase.rpc('decide_pandit_verification', params: {
      'p_pandit': panditId,
      'p_expected_status': fromStatus,
      'p_to_status': toStatus,
      'p_reason': reason?.trim(),
    });
  }

  Future<void> addReviewNote(
      {required String panditId, required String note}) async {
    if (!supabaseReady) return;
    await supabase.from('kyc_review_notes').insert({
      'pandit_id': panditId,
      'reviewer_id': currentUserId,
      'note': note.trim(),
    });
  }
}

final verificationRepositoryProvider =
    Provider<VerificationRepository>((ref) => const VerificationRepository());

/// Which bucket of the queue the admin screen is looking at.
final adminQueueFilterProvider = StateProvider<String>((ref) => 'pending');
final adminQueuePageProvider = StateProvider<int>((ref) => 0);
final adminQueueSearchProvider = StateProvider<String>((ref) => '');
final adminQueueSortProvider = StateProvider<String>((ref) => 'newest');

final adminQueueProvider = FutureProvider<List<VerificationCase>>((ref) {
  final status = ref.watch(adminQueueFilterProvider);
  final page = ref.watch(adminQueuePageProvider);
  final search = ref.watch(adminQueueSearchProvider);
  final sort = ref.watch(adminQueueSortProvider);
  return ref
      .watch(verificationRepositoryProvider)
      .queue(status: status, page: page, search: search, sort: sort);
});

final myCertificatesProvider = FutureProvider<List<Certificate>>(
  (ref) => ref.watch(verificationRepositoryProvider).myCertificates(),
);

final myGuruReferencesProvider = FutureProvider<List<GuruReference>>(
  (ref) => ref.watch(verificationRepositoryProvider).myGuruReferences(),
);

final myKycDocumentsProvider = FutureProvider<List<KycDocument>>(
  (ref) => ref.watch(verificationRepositoryProvider).myKycDocuments(),
);
