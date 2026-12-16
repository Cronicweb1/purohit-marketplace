import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/session.dart';
import '../../data/verification_repository.dart';
import '../../data/storage_repository.dart';
import '../../core/format.dart';
import '../../core/supabase_providers.dart';
import '../../models/verification.dart';
import '../../theme/app_theme.dart';
import '../../widgets/feedback.dart';
import '../../widgets/video_kyc_link.dart';
import '../../widgets/skeletons.dart';
import '../../widgets/states.dart';

/// The admin verification console.
///
/// Intentionally one screen, not a dashboard. The only thing an admin must do
/// inside the app is turn a pending purohit into an approved (or rejected) one;
/// anything analytical is better done in the Supabase SQL editor.
///
/// Access is gated twice, and the second gate is the real one:
///   * the UI hides itself unless the JWT carries `app_metadata.role = 'admin'`
///   * `pandit_public_read`, `certs_owner`, `guru_owner`, `ve_insert` and the
///     `guard_pandit_status()` trigger all re-check `is_admin()` server-side.
/// A tampered client therefore gets an empty list and a failed write, not data.
class AdminPage extends ConsumerWidget {
  const AdminPage({super.key});

  static const _filters = <String, String>{
    'pending': 'Pending',
    'under_review': 'Under review',
    'approved': 'Approved',
    'rejected': 'Rejected',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);

    if (!session.canReviewKyc) {
      return Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Back to the app',
            icon: const Icon(Icons.arrow_back),
            onPressed: () => context.go('/jobs'),
          ),
          title: const Text('Admin'),
        ),
        body: const _NotAnAdmin(),
      );
    }

    final filter = ref.watch(adminQueueFilterProvider);
    final page = ref.watch(adminQueuePageProvider);
    final search = ref.watch(adminQueueSearchProvider);
    final sort = ref.watch(adminQueueSortProvider);
    final queue = ref.watch(adminQueueProvider);

    return Scaffold(
      appBar: AppBar(
        // /admin sits outside the StatefulShellRoute, so there is no bottom
        // navigation bar here, and admin sign-in lands with `go` rather than
        // `push`, so there is no back stack either. Without these two controls
        // an admin who signs in through /admin-sign-in has no way out of this
        // screen short of killing the app.
        leading: IconButton(
          tooltip: 'Back to the app',
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.go('/jobs'),
        ),
        title: const Text('Verification console'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () => ref.invalidate(adminQueueProvider),
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (value) {
              if (value == 'app') {
                context.go('/jobs');
              } else {
                ref.read(sessionProvider.notifier).signOut();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'app',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.home_outlined),
                  title: Text('Back to the app'),
                ),
              ),
              PopupMenuItem(
                value: 'signout',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.logout),
                  title: Text('Sign out'),
                ),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          const VideoKycLink(),
          if (!session.isAdmin)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: Gap.lg),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Reviewer access: assigned cases are read-only. Final decisions require an admin.',
                  style: TextStyle(fontSize: 12, color: AppColors.inkMuted),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.lg, Gap.sm, Gap.lg, 0),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: 'Search purohit by name',
                isDense: true,
              ),
              onChanged: (value) {
                ref.read(adminQueueSearchProvider.notifier).state = value;
                ref.read(adminQueuePageProvider.notifier).state = 0;
              },
            ),
          ),
          SizedBox(
            height: 56,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: Gap.lg),
              children: [
                for (final entry in _filters.entries)
                  Padding(
                    padding: const EdgeInsets.only(right: Gap.sm, top: Gap.sm),
                    child: ChoiceChip(
                      label: Text(entry.value),
                      selected: filter == entry.key,
                      onSelected: (_) {
                        ref.read(adminQueueFilterProvider.notifier).state =
                            entry.key;
                        ref.read(adminQueuePageProvider.notifier).state = 0;
                      },
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.lg),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                const Text('Sort by',
                    style: TextStyle(color: AppColors.inkMuted)),
                const SizedBox(width: Gap.sm),
                DropdownButton<String>(
                  value: sort,
                  items: const [
                    DropdownMenuItem(value: 'newest', child: Text('Newest')),
                    DropdownMenuItem(value: 'oldest', child: Text('Oldest')),
                    DropdownMenuItem(value: 'name', child: Text('Name')),
                  ],
                  onChanged: (value) {
                    if (value == null) return;
                    ref.read(adminQueueSortProvider.notifier).state = value;
                    ref.read(adminQueuePageProvider.notifier).state = 0;
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: AppColors.hairline),
          Expanded(
            // Pull-to-refresh wraps every branch: an admin who lands on an
            // empty or failed queue still expects a pull to retry it.
            child: RefreshIndicator(
              onRefresh: () async => ref.invalidate(adminQueueProvider),
              color: AppColors.saffron,
              child: queue.when(
                loading: () => const TileListSkeleton(count: 4),
                error: (e, _) => RefreshableBody(
                  child: ErrorView(
                    error: e,
                    onRetry: () => ref.invalidate(adminQueueProvider),
                  ),
                ),
                data: (cases) {
                  if (cases.isEmpty) {
                    return RefreshableBody(
                      child: EmptyState(
                        icon: Icons.verified_outlined,
                        title: page > 0
                            ? 'No more cases'
                            : search.trim().isEmpty
                                ? 'Queue is clear'
                                : 'No matching cases',
                        message: page > 0
                            ? 'You are at the end of this queue.'
                            : search.trim().isEmpty
                                ? 'Nothing ${_filters[filter]!.toLowerCase()}. Pull down to check again.'
                                : 'No ${_filters[filter]!.toLowerCase()} cases match “$search”.',
                        action: page > 0
                            ? OutlinedButton.icon(
                                onPressed: () => ref
                                    .read(adminQueuePageProvider.notifier)
                                    .state--,
                                icon: const Icon(Icons.chevron_left),
                                label: const Text('Previous page'),
                              )
                            : null,
                      ),
                    );
                  }
                  return ListView.separated(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(
                      Gap.lg,
                      Gap.lg,
                      Gap.lg,
                      Gap.xxl,
                    ),
                    itemCount: cases.length + 1,
                    separatorBuilder: (_, __) => const SizedBox(height: Gap.md),
                    itemBuilder: (_, i) {
                      if (i == cases.length) {
                        return Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            TextButton.icon(
                              onPressed: page == 0
                                  ? null
                                  : () {
                                      ref
                                          .read(adminQueuePageProvider.notifier)
                                          .state--;
                                    },
                              icon: const Icon(Icons.chevron_left),
                              label: const Text('Previous'),
                            ),
                            Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: Gap.md),
                                child: Text('Page ${page + 1}')),
                            TextButton.icon(
                              onPressed: cases.length < 50
                                  ? null
                                  : () {
                                      ref
                                          .read(adminQueuePageProvider.notifier)
                                          .state++;
                                    },
                              icon: const Icon(Icons.chevron_right),
                              label: const Text('Next'),
                            ),
                          ],
                        );
                      }
                      return _CaseCard(
                          item: cases[i],
                          canDecide: session.isAdmin,
                          canAddNote: session.canReviewKyc);
                    },
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CaseCard extends ConsumerStatefulWidget {
  const _CaseCard(
      {required this.item, required this.canDecide, required this.canAddNote});
  final VerificationCase item;
  final bool canDecide;
  final bool canAddNote;

  @override
  ConsumerState<_CaseCard> createState() => _CaseCardState();
}

class _CaseCardState extends ConsumerState<_CaseCard> {
  bool _busy = false;
  bool _savingNote = false;
  final _noteController = TextEditingController();

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _saveNote() async {
    final note = _noteController.text.trim();
    if (note.isEmpty) return;
    setState(() => _savingNote = true);
    try {
      await ref.read(verificationRepositoryProvider).addReviewNote(
            panditId: widget.item.panditId,
            note: note,
          );
      _noteController.clear();
      ref.invalidate(adminQueueProvider);
      if (mounted)
        showAppSnack(context, 'Review note saved.', tone: SnackTone.success);
    } catch (e) {
      if (mounted)
        showAppSnack(context, 'Could not save note: $e',
            tone: SnackTone.danger);
    } finally {
      if (mounted) setState(() => _savingNote = false);
    }
  }

  Future<void> _decide(String to) async {
    final item = widget.item;

    // Rejecting without a reason is unusable for the purohit, who then has no
    // idea what to fix. Approving without proof defeats the whole queue.
    String? reason;
    if (to == 'rejected') {
      reason = await _askReason();
      if (reason == null) return;
    } else if (to == 'approved' && !item.canApprove) {
      showAppSnack(context,
          'Approval requires identity, training proof, and a completed interview.',
          tone: SnackTone.neutral);
      return;
    }

    setState(() => _busy = true);
    try {
      await ref.read(verificationRepositoryProvider).decide(
            panditId: item.panditId,
            fromStatus: item.status,
            toStatus: to,
            reason: reason,
          );
      ref.invalidate(adminQueueProvider);
      if (!mounted) return;
      showAppSnack(
        context,
        '${item.fullName} marked $to.',
        tone: to == 'rejected' ? SnackTone.neutral : SnackTone.success,
      );
    } catch (e) {
      if (!mounted) return;
      showAppSnack(context, 'Failed: $e', tone: SnackTone.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _askReason() async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reason for rejection'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 3,
          decoration: const InputDecoration(
            hintText: 'Certificate could not be verified with the institution.',
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final v = controller.text.trim();
              if (v.isEmpty) return;
              Navigator.pop(ctx, v);
            },
            child: const Text('Reject'),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppRadius.card),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Theme(
        // The default divider on an ExpansionTile fights the card border.
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: Gap.lg),
          childrenPadding: const EdgeInsets.fromLTRB(Gap.lg, 0, Gap.lg, Gap.lg),
          title: Text(item.fullName,
              style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              [
                if (item.cityLabel != null) item.cityLabel!,
                if (item.experienceYears != null) '${item.experienceYears} yrs',
                item.hasProof ? 'proof attached' : 'no proof',
              ].join(' · '),
              style: const TextStyle(fontSize: 12, color: AppColors.inkMuted),
            ),
          ),
          children: [
            if ((item.bio ?? '').isNotEmpty) ...[
              Align(
                alignment: Alignment.centerLeft,
                child: Text(item.bio!,
                    style: const TextStyle(
                        fontSize: 13, height: 1.5, color: AppColors.inkMuted)),
              ),
              const SizedBox(height: Gap.md),
            ],
            if (item.dob != null) ...[
              _Row('Date of birth',
                  '${formatDate(item.dob!)} (${ageFrom(item.dob!)} years)'),
              const SizedBox(height: Gap.sm),
            ],
            if (item.languages.isNotEmpty) ...[
              _Row('Languages', item.languages.join(', ')),
              const SizedBox(height: Gap.sm),
            ],
            for (final d in item.kycDocuments) ...[
              _ProofBlock(
                icon: Icons.badge_outlined,
                title: '${d.roleLabel} \u00b7 ${d.typeLabel}',
                privatePath:
                    d.storageProvider == 'supabase' ? d.storagePath : null,
                lines: [
                  'File: ${d.storagePath}',
                  if (d.sizeBytes != null) d.readableSize,
                ],
              ),
              const SizedBox(height: Gap.sm),
            ],
            if (!item.hasIdentityDocument) ...[
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'No ID card on file. This purohit registered before ID '
                  'upload existed, or skipped it.',
                  style: TextStyle(fontSize: 13, color: AppColors.warning),
                ),
              ),
              const SizedBox(height: Gap.sm),
            ],
            for (final c in item.certificates) ...[
              _ProofBlock(
                icon: Icons.workspace_premium_outlined,
                title:
                    '${c.evidenceType == 'academic_transcript' ? 'Academic transcript' : 'Certificate'} · ${c.institution}',
                privatePath: c.isStoredObject ? c.storagePath : null,
                lines: [
                  if (c.issuedOn != null)
                    'Issued ${c.issuedOn!.year}-'
                        '${c.issuedOn!.month.toString().padLeft(2, '0')}-'
                        '${c.issuedOn!.day.toString().padLeft(2, '0')}',
                  c.hasDocument
                      ? 'Document: ${c.storagePath}'
                      : 'Document not uploaded yet',
                ],
              ),
              const SizedBox(height: Gap.sm),
            ],
            for (final g in item.guruReferences) ...[
              _ProofBlock(
                icon: Icons.self_improvement_outlined,
                title: g.guruName,
                lines: [
                  if (g.gurukulName != null) g.gurukulName!,
                  if (g.yearsStudied != null) 'Studied ${g.yearsStudied} years',
                  if (g.hasPhone) 'Phone: ${g.guruPhone}',
                  if (g.notes != null) g.notes!,
                ],
              ),
              const SizedBox(height: Gap.sm),
            ],
            for (final interview in item.interviews) ...[
              _Row(
                  'Video interview',
                  '${interview.status} · ${formatDate(interview.createdAt)}'
                      '${interview.completedAt == null ? '' : ' · completed ${formatDate(interview.completedAt!)}'}'),
              _Row(
                'Assigned reviewer',
                interview.reviewerId == currentUserId
                    ? 'You'
                    : 'Another reviewer',
              ),
              _Row(
                'ID capture checklist',
                '${interview.hasIdFront ? 'Front captured' : 'Front missing'}'
                    '${interview.requiresIdBack ? ' · ${interview.hasIdBack ? 'Back captured' : 'Back missing'}' : ' · Back not required'}',
              ),
              const SizedBox(height: Gap.sm),
              for (final capture in interview.captures) ...[
                _ProofBlock(
                  icon: capture.category.startsWith('id_')
                      ? Icons.badge_outlined
                      : Icons.description_outlined,
                  title:
                      '${capture.label} · ${capture.category.replaceAll('_', ' ')}',
                  privatePath: capture.storagePath,
                  bucket: kKycInterviewBucket,
                  lines: [
                    if (interview.consentAt != null)
                      'Consent: ${formatDate(interview.consentAt!)}',
                  ],
                ),
                const SizedBox(height: Gap.sm),
              ],
            ],
            if (item.reviewNotes.isNotEmpty) ...[
              const _Row('Review notes', ''),
              for (final note in item.reviewNotes)
                Padding(
                  padding: const EdgeInsets.only(top: Gap.xs),
                  child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                          '${note.createdAt == null ? '' : '${formatDate(note.createdAt!)} · '}${note.note}',
                          style: const TextStyle(
                              fontSize: 13, color: AppColors.inkMuted))),
                ),
              const SizedBox(height: Gap.sm),
            ],
            if (widget.canAddNote) ...[
              TextField(
                controller: _noteController,
                maxLength: 2000,
                maxLines: 2,
                decoration: const InputDecoration(
                    labelText: 'Add internal review note'),
              ),
              Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: _savingNote ? null : _saveNote,
                    icon: const Icon(Icons.note_add_outlined),
                    label: Text(_savingNote ? 'Saving…' : 'Save note'),
                  )),
            ],
            if (!item.hasProof)
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'A private academic transcript or reachable guru reference is required.',
                  style: TextStyle(fontSize: 13, color: AppColors.warning),
                ),
              ),
            const SizedBox(height: Gap.md),
            if (!item.hasCompletedInterview)
              const Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                      padding: EdgeInsets.only(bottom: Gap.sm),
                      child: Text(
                          'Complete the video interview before approval.',
                          style: TextStyle(
                              fontSize: 13, color: AppColors.warning)))),
            _Row(
                'Identity check',
                item.hasIdentityDocument
                    ? 'Document on file'
                    : 'Missing required ID'),
            const SizedBox(height: Gap.xs),
            _Row(
                'Training check',
                item.hasProof
                    ? 'Transcript or guru reference on file'
                    : 'Missing transcript or guru reference'),
            const SizedBox(height: Gap.xs),
            _Row('Interview check',
                item.hasCompletedInterview ? 'Completed' : 'Incomplete'),
            const SizedBox(height: Gap.md),
            if (_busy)
              const Center(child: CircularProgressIndicator())
            else if (widget.canDecide)
              Wrap(
                spacing: Gap.sm,
                runSpacing: Gap.sm,
                children: [
                  if (item.status == 'pending' || item.status == 'rejected')
                    OutlinedButton(
                      onPressed: () => _decide('under_review'),
                      child: const Text('Under review'),
                    ),
                  if (item.status == 'under_review')
                    FilledButton(
                      onPressed:
                          item.canApprove ? () => _decide('approved') : null,
                      child: const Text('Approve'),
                    ),
                  if (item.status == 'pending' || item.status == 'under_review')
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.danger),
                      onPressed: () => _decide('rejected'),
                      child: const Text('Reject'),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerLeft,
        child: Text('$label: $value',
            style: const TextStyle(fontSize: 13, color: AppColors.inkMuted)),
      );
}

class _ProofBlock extends StatelessWidget {
  const _ProofBlock({
    required this.icon,
    required this.title,
    required this.lines,
    this.privatePath,
    this.bucket = kVerificationBucket,
  });

  final IconData icon;
  final String title;
  final List<String> lines;
  final String? privatePath;
  final String bucket;

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(Gap.md),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(AppRadius.field),
          border: Border.all(color: AppColors.hairline),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: AppColors.saffronDark),
            const SizedBox(width: Gap.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600)),
                  if (privatePath != null)
                    _PrivateDocumentButton(path: privatePath!, bucket: bucket),
                  for (final l in lines)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(l,
                          style: const TextStyle(
                              fontSize: 12, color: AppColors.inkMuted)),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
}

class _PrivateDocumentButton extends ConsumerWidget {
  const _PrivateDocumentButton({required this.path, required this.bucket});
  final String path;
  final String bucket;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton(
        onPressed: () async {
          final url = await ref.read(storageRepositoryProvider).signedUrl(
                bucket: bucket,
                path: path,
              );
          if (!context.mounted) return;
          if (url == null) {
            showAppSnack(context, 'Could not open this private document.',
                tone: SnackTone.neutral);
            return;
          }
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Private document'),
              content: InteractiveViewer(
                child: Image.network(url,
                    errorBuilder: (_, __, ___) =>
                        const Text('Could not load document.')),
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Close')),
              ],
            ),
          );
        },
        child: const Text('View private document'),
      );
}

class _NotAnAdmin extends StatelessWidget {
  const _NotAnAdmin();

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(Gap.xxl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_outline,
                  size: 40, color: AppColors.inkFaint),
              const SizedBox(height: Gap.lg),
              const Text('Admins only',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(height: Gap.sm),
              const Text(
                'This account does not carry the admin role. The role lives in '
                'the auth token and can only be granted from the Supabase '
                'dashboard, so it cannot be requested from inside the app.',
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 14, height: 1.5, color: AppColors.inkMuted),
              ),
              const SizedBox(height: Gap.xl),
              OutlinedButton(
                onPressed: () => context.go('/jobs'),
                child: const Text('Back to the app'),
              ),
            ],
          ),
        ),
      );
}
