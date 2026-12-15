import 'package:flutter_test/flutter_test.dart';
import 'package:purohit/models/verification.dart';

void main() {
  VerificationCase caseWith({
    List<Certificate> certificates = const [],
    List<GuruReference> gurus = const [],
  }) =>
      VerificationCase(
        panditId: 'test',
        fullName: 'Test',
        status: 'pending',
        certificates: certificates,
        guruReferences: gurus,
      );

  test('legacy certificates and external links do not qualify', () {
    expect(
      caseWith(certificates: const [
        Certificate(
            id: 1,
            kind: 'degree',
            institution: 'School',
            storagePath: 'id/file'),
      ]).hasProof,
      isFalse,
    );
    expect(
      caseWith(certificates: const [
        Certificate(
            id: 2,
            kind: 'degree',
            institution: 'School',
            evidenceType: 'academic_transcript',
            storageProvider: 'external_link',
            storagePath: 'https://example.com'),
      ]).hasProof,
      isFalse,
    );
  });

  test('private transcript or contactable guru qualifies', () {
    expect(
      caseWith(certificates: const [
        Certificate(
            id: 1,
            kind: 'degree',
            institution: 'School',
            evidenceType: 'academic_transcript',
            storagePath: 'id/file'),
      ]).hasProof,
      isTrue,
    );
    expect(
      caseWith(gurus: const [
        GuruReference(id: 1, guruName: 'Guru Ji', guruPhone: '9876543210'),
      ]).hasProof,
      isTrue,
    );
    expect(
      caseWith(gurus: const [
        GuruReference(id: 2, guruName: 'Guru Ji', guruPhone: 'not-provided'),
      ]).hasProof,
      isFalse,
    );
  });
}
