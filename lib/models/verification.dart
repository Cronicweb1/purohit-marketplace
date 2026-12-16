import 'kyc_document.dart';

/// Proof-of-training records shown to an admin during verification.
///
/// Two independent paths exist on purpose: many practising purohits never
/// attended a formal Gurukul, so a documented guru reference has to carry the
/// same weight as a certificate. `certificates` and `guru_references` are both
/// owner-or-admin only under RLS — they are never public.
class Certificate {
  const Certificate({
    required this.id,
    required this.kind,
    required this.institution,
    this.issuedOn,
    this.evidenceType = 'certificate',
    this.storageProvider = 'supabase',
    this.storagePath = '',
  });

  final int id;
  final String kind;
  final String institution;
  final DateTime? issuedOn;
  final String evidenceType;
  final String storageProvider;
  final String storagePath;

  bool get hasDocument =>
      storagePath.isNotEmpty && storagePath != 'pending-upload';

  /// True when the scan lives in our own private bucket rather than being a
  /// link to somebody else's Drive.
  bool get isStoredObject => storageProvider == 'supabase' && hasDocument;

  /// The row only ever stores a path/URL, never the file itself.
  String? get documentUrl =>
      storageProvider == 'external_link' && hasDocument ? storagePath : null;

  static Certificate fromMap(Map<String, dynamic> m) => Certificate(
        id: (m['id'] as num).toInt(),
        kind: m['kind'] as String? ?? 'gurukul',
        institution: m['institution'] as String? ?? '',
        issuedOn: m['issued_on'] == null
            ? null
            : DateTime.tryParse(m['issued_on'].toString()),
        evidenceType: m['evidence_type'] as String? ?? 'certificate',
        storageProvider: m['storage_provider'] as String? ?? 'supabase',
        storagePath: m['storage_path'] as String? ?? '',
      );
}

class GuruReference {
  const GuruReference({
    required this.id,
    required this.guruName,
    required this.guruPhone,
    this.gurukulName,
    this.yearsStudied,
    this.notes,
  });

  final int id;
  final String guruName;

  /// Non-nullable since `0005_guru_phone_required.sql`: an unreachable guru is
  /// an unverifiable reference. Rows that predate the migration were backfilled
  /// with the `not-provided` sentinel rather than deleted — they are a real
  /// purohit's only proof of training — so read through [hasPhone], never
  /// [guruPhone] directly.
  final String guruPhone;

  static const notProvided = 'not-provided';

  bool get hasPhone {
    final digits = guruPhone.replaceAll(RegExp(r'[^0-9]'), '');
    return digits.length >= 10 && digits.length <= 15;
  }

  final String? gurukulName;
  final int? yearsStudied;
  final String? notes;

  static GuruReference fromMap(Map<String, dynamic> m) => GuruReference(
        id: (m['id'] as num).toInt(),
        guruName: m['guru_name'] as String? ?? '',
        guruPhone: m['guru_phone'] as String? ?? '',
        gurukulName: m['gurukul_name'] as String?,
        yearsStudied: (m['years_studied'] as num?)?.toInt(),
        notes: m['notes'] as String?,
      );
}

/// One row of the admin verification queue: the purohit plus everything an
/// admin needs to decide, fetched in a single embedded select.
class VerificationCase {
  const VerificationCase({
    required this.panditId,
    required this.fullName,
    required this.status,
    this.cityLabel,
    this.experienceYears,
    this.dob,
    this.bio,
    this.languages = const [],
    this.certificates = const [],
    this.guruReferences = const [],
    this.kycDocuments = const [],
    this.interviews = const [],
    this.reviewNotes = const [],
    this.submittedAt,
  });

  final String panditId;
  final String fullName;

  /// Raw enum text from Postgres: pending | under_review | approved | rejected.
  final String status;
  final String? cityLabel;
  final int? experienceYears;

  /// Null for purohits who registered before migration 0007.
  final DateTime? dob;
  final String? bio;
  final List<String> languages;
  final List<Certificate> certificates;
  final List<GuruReference> guruReferences;
  final List<KycDocument> kycDocuments;
  final List<KycInterviewSummary> interviews;
  final List<KycReviewNote> reviewNotes;
  final DateTime? submittedAt;

  /// An admin should never approve someone with neither proof on file.
  bool get hasProof =>
      certificates.any(
          (c) => c.evidenceType == 'academic_transcript' && c.isStoredObject) ||
      guruReferences.any((g) => g.guruName.trim().length >= 3 && g.hasPhone) ||
      interviews.any((i) =>
          i.status == 'completed' &&
          i.captures.any(
              (c) => c.category == 'transcript' || c.category == 'custom'));

  KycInterviewSummary? get latestInterview => interviews.isEmpty
      ? null
      : interviews.reduce((a, b) => a.createdAt.isAfter(b.createdAt) ? a : b);

  bool get hasCompletedInterview =>
      interviews.any((i) => i.status == 'completed' && i.idCaptureComplete);
  bool get canApprove =>
      hasProof && hasIdentityDocument && hasCompletedInterview;

  KycDocument? get identityDocument {
    for (final d in kycDocuments) {
      if (d.isIdentity) return d;
    }
    return null;
  }

  KycDocument? get addressDocument {
    for (final d in kycDocuments) {
      if (!d.isIdentity) return d;
    }
    return null;
  }

  /// Training proof says someone can perform the ceremony. This says we know
  /// who they are - a separate question, and the one a family cares about.
  bool get hasIdentityDocument {
    final d = identityDocument;
    return d != null &&
        d.storageProvider == 'supabase' &&
        d.storagePath.isNotEmpty &&
        d.storagePath != 'pending-upload';
  }

  static VerificationCase fromMap(Map<String, dynamic> m) {
    final profile = m['profiles'] as Map<String, dynamic>?;
    final city = m['cities'] as Map<String, dynamic>?;
    return VerificationCase(
      panditId: m['id'].toString(),
      fullName: profile?['full_name'] as String? ?? 'Unnamed purohit',
      status: m['status'] as String? ?? 'pending',
      cityLabel: city == null ? null : '${city['name']}, ${city['state']}',
      experienceYears: (m['experience_years'] as num?)?.toInt(),
      dob: m['dob'] == null ? null : DateTime.tryParse(m['dob'].toString()),
      bio: m['bio'] as String?,
      languages: (m['languages'] as List?)?.map((e) => e.toString()).toList() ??
          const [],
      certificates: ((m['certificates'] as List?) ?? const [])
          .map((e) => Certificate.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList(),
      guruReferences: ((m['guru_references'] as List?) ?? const [])
          .map(
              (e) => GuruReference.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList(),
      kycDocuments: ((m['kyc_documents'] as List?) ?? const [])
          .map((e) => KycDocument.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList(),
      interviews: ((m['kyc_interviews'] as List?) ?? const [])
          .map((e) =>
              KycInterviewSummary.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList(),
      reviewNotes: ((m['kyc_review_notes'] as List?) ?? const [])
          .map(
              (e) => KycReviewNote.fromMap(Map<String, dynamic>.from(e as Map)))
          .toList(),
      submittedAt: m['created_at'] == null
          ? null
          : DateTime.tryParse(m['created_at'].toString()),
    );
  }
}

class KycReviewNote {
  const KycReviewNote(
      {required this.reviewerId, required this.note, required this.createdAt});
  final String reviewerId;
  final String note;
  final DateTime? createdAt;
  static KycReviewNote fromMap(Map<String, dynamic> m) => KycReviewNote(
        reviewerId: m['reviewer_id']?.toString() ?? '',
        note: m['note']?.toString() ?? '',
        createdAt: DateTime.tryParse(m['created_at']?.toString() ?? ''),
      );
}

class KycInterviewCapture {
  const KycInterviewCapture(
      {required this.category, required this.label, required this.storagePath});
  final String category;
  final String label;
  final String storagePath;
  static KycInterviewCapture fromMap(Map<String, dynamic> m) =>
      KycInterviewCapture(
          category: m['category'] as String? ?? '',
          label: m['label'] as String? ?? 'Evidence',
          storagePath: m['storage_path'] as String? ?? '');
}

class KycInterviewSummary {
  const KycInterviewSummary(
      {required this.status,
      required this.reviewerId,
      required this.idType,
      required this.createdAt,
      this.consentAt,
      this.completedAt,
      this.captures = const []});
  final String status;
  final String reviewerId;
  final String idType;
  final DateTime createdAt;
  final DateTime? consentAt;
  final DateTime? completedAt;
  final List<KycInterviewCapture> captures;
  bool get requiresIdBack => const {'aadhaar', 'voter_id'}.contains(idType);
  bool get hasIdFront => captures.any((c) => c.category == 'id_front');
  bool get hasIdBack => captures.any((c) => c.category == 'id_back');
  bool get idCaptureComplete => hasIdFront && (!requiresIdBack || hasIdBack);
  static KycInterviewSummary
      fromMap(Map<String, dynamic> m) =>
          KycInterviewSummary(
              status: m['status'] as String? ?? 'open',
              reviewerId: m['reviewer_id'] as String? ?? '',
              idType: m['id_type'] as String? ?? '',
              createdAt: DateTime.tryParse(m['created_at']?.toString() ?? '') ??
                  DateTime.fromMillisecondsSinceEpoch(0),
              consentAt: DateTime.tryParse(m['consent_at']?.toString() ?? ''),
              completedAt:
                  DateTime.tryParse(m['completed_at']?.toString() ?? ''),
              captures:
                  ((m['kyc_interview_captures'] as List?) ?? const [])
                      .map((e) => KycInterviewCapture.fromMap(
                          Map<String, dynamic>.from(e as Map)))
                      .toList());
}
