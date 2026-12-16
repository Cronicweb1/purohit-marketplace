import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format.dart';
import '../../core/l10n/locale_controller.dart';
import '../../core/session.dart';
import '../../data/profile_repository.dart';
import '../../data/reference_repository.dart';
import '../../models/ritual.dart';
import '../../theme/app_theme.dart';
import '../../widgets/skeletons.dart';
import '../../widgets/states.dart';
import '../../widgets/language_picker.dart';

/// The only surface that works before sign-in.
///
/// `rituals`, `cities` and approved `pandit_profiles` are the three things the
/// RLS policies expose to the anon key. Everything else needs a session, so this
/// is what an unauthenticated visitor is allowed to see — and it is enough to
/// show what the app is for before asking for an email.
class RitualsView extends ConsumerStatefulWidget {
  const RitualsView({super.key, this.standalone = false});

  /// True when reached at `/browse` while signed out — adds a sign-in action.
  final bool standalone;

  @override
  ConsumerState<RitualsView> createState() => _RitualsViewState();
}

class _RitualsViewState extends ConsumerState<RitualsView> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final rituals = ref.watch(bookableRitualsProvider);
    final pandits = ref.watch(approvedPanditsProvider);
    final session = ref.watch(sessionProvider);
    final t = ref.watch(stringsProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(t.browseTitle),
        automaticallyImplyLeading: false,
        actions: [
          const LanguageButton(),
          if (widget.standalone)
            TextButton(
              onPressed: () => context.go('/sign-in'),
              child: Text(t.signIn),
            ),
        ],
      ),
      body: RefreshIndicator(
        color: AppColors.saffron,
        onRefresh: () async {
          ref.invalidate(ritualsProvider);
          ref.invalidate(approvedPanditsProvider);
        },
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(Gap.lg, 0, Gap.lg, Gap.sm),
                child: TextField(
                  decoration: InputDecoration(
                    hintText: t.searchCeremonyHint,
                    prefixIcon: Icon(Icons.search, size: 20),
                  ),
                  onChanged: (v) => setState(() => _query = v),
                ),
              ),
            ),
            if (session.status == SessionStatus.signedOut)
              SliverToBoxAdapter(
                child: NoticeBanner(
                  icon: Icons.lock_outline,
                  message: t.signInToPostBanner,
                ),
              ),
            SliverToBoxAdapter(child: SectionHeader(title: t.ceremoniesTitle)),
            rituals.when(
              loading: () => const SliverToBoxAdapter(
                child: TileSkeletonColumn(count: 5),
              ),
              error: (e, _) => SliverToBoxAdapter(
                child: ErrorView(
                  error: e,
                  onRetry: () => ref.invalidate(ritualsProvider),
                ),
              ),
              data: (list) {
                final filtered = list.where((r) => r.matches(_query)).toList();
                if (filtered.isEmpty) {
                  return SliverToBoxAdapter(
                    child: EmptyState(
                      icon: Icons.search_off,
                      title: t.noCeremonyMatches,
                      message: t.noCeremonyMatchesBody,
                    ),
                  );
                }
                return SliverPadding(
                  padding: const EdgeInsets.symmetric(horizontal: Gap.lg),
                  sliver: SliverList.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const SizedBox(height: Gap.sm),
                    itemBuilder: (ctx, i) => _RitualTile(
                      ritual: filtered[i],
                      // Straight to the ceremony page, which explains the rite
                      // and carries the post/sign-in call to action itself.
                      onTap: () =>
                          context.push('/ceremony/${filtered[i].slug}'),
                    ),
                  ),
                );
              },
            ),
            SliverToBoxAdapter(
                child: SectionHeader(title: t.verifiedPurohitsTitle)),
            pandits.when(
              loading: () => const SliverToBoxAdapter(
                child: TileSkeletonColumn(count: 3),
              ),
              error: (e, _) => SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(Gap.lg),
                  child: Text(
                    t.couldNotLoadPurohits,
                    style: TextStyle(color: AppColors.inkFaint),
                  ),
                ),
              ),
              data: (list) {
                if (list.isEmpty) {
                  return SliverToBoxAdapter(
                    child: EmptyState(
                      icon: Icons.person_search,
                      title: t.noVerifiedPurohits,
                      message: t.noVerifiedPurohitsBody,
                    ),
                  );
                }
                return SliverPadding(
                  padding:
                      const EdgeInsets.fromLTRB(Gap.lg, 0, Gap.lg, Gap.xxl),
                  sliver: SliverList.separated(
                    itemCount: list.length,
                    separatorBuilder: (_, __) => const SizedBox(height: Gap.sm),
                    itemBuilder: (ctx, i) => _PanditTile(row: list[i]),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _RitualTile extends StatelessWidget {
  const _RitualTile({required this.ritual, required this.onTap});

  final Ritual ritual;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final duration = ritual.typicalDurationMinutes;
    final hindi = Localizations.localeOf(context).languageCode == 'hi';
    final displayName = hindi && ritual.nameHi?.isNotEmpty == true
        ? ritual.nameHi!
        : ritual.name;
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        onTap: onTap,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: Gap.lg,
          vertical: Gap.xs,
        ),
        leading: Container(
          height: 40,
          width: 40,
          decoration: BoxDecoration(
            color: AppColors.marigold.withValues(alpha: 0.22),
            borderRadius: BorderRadius.circular(10),
          ),
          alignment: Alignment.center,
          child: Text(
            initialsOf(displayName),
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.saffronDark,
            ),
          ),
        ),
        title: Text(
          displayName,
          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
        ),
        subtitle: Text(
          [
            if (hindi && ritual.nameHi != null) ritual.name,
            if (!hindi && ritual.nameHi != null) ritual.nameHi!,
            if (ritual.isMultiDay)
              Localizations.localeOf(context).languageCode == 'hi'
                  ? 'कई दिनों का'
                  : 'Multi-day'
            else if (duration != null)
              '${(duration / 60).toStringAsFixed(duration % 60 == 0 ? 0 : 1)} hr',
          ].join(' · '),
          style: const TextStyle(fontSize: 12.5, color: AppColors.inkMuted),
        ),
        trailing: const Icon(Icons.chevron_right, color: AppColors.inkFaint),
      ),
    );
  }
}

class _PanditTile extends ConsumerWidget {
  const _PanditTile({required this.row});

  final Map<String, dynamic> row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = ref.watch(stringsProvider);
    final profile = row['profiles'];
    final name =
        profile is Map ? '${profile['full_name'] ?? 'Purohit'}' : 'Purohit';
    final years = row['experience_years'];
    final fee = row['base_fee'];
    final bio = row['bio'];

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(Gap.lg),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CircleAvatar(
              radius: 22,
              backgroundColor: AppColors.saffron.withValues(alpha: 0.16),
              child: Text(
                initialsOf(name),
                style: const TextStyle(
                  color: AppColors.saffronDark,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: Gap.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          name,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      const SizedBox(width: Gap.xs),
                      const Icon(Icons.verified,
                          size: 15, color: AppColors.success),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (years != null)
                        t.experienceYears((years as num).toInt()),
                      if (fee != null) t.fromFee(formatMoney(fee as num)),
                    ].join(' · '),
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: AppColors.inkMuted,
                    ),
                  ),
                  if (bio is String && bio.trim().isNotEmpty) ...[
                    const SizedBox(height: Gap.sm),
                    Text(
                      bio.trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        height: 1.35,
                        color: AppColors.inkMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
