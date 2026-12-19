import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/split.dart';
import '../../features/workout/camera_tracker_screen.dart';
import '../coach/coach_engagement.dart' show MyHabitsCard, myHabitsProvider;
import '../community/community.dart';
import '../location.dart';
import '../screens/coaching_tab.dart';
import '../screens/progress_screen.dart';
import '../gym/my_gym_screen.dart' show NotificationsScreen;
import '../screens/workout_screen.dart';
import '../shop/shop.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'gyms_screen.dart';

/// The member's home: today's workout, form check, numbers, and gyms nearby.
class MemberHome extends ConsumerWidget {
  const MemberHome({super.key, this.onSeeGyms, this.onTrain});
  final VoidCallback? onSeeGyms, onTrain;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final me = ref.watch(meProvider).value;
    final unreadNotes = ref.watch(notificationsProvider).value?.$2 ?? 0;
    final unreadChat = ref.watch(unreadCountProvider);
    final hour = DateTime.now().hour;
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(activeProgramProvider);
        ref.invalidate(summaryProvider);
        ref.invalidate(discoverGymsProvider);
        ref.invalidate(myHabitsProvider);
      },
      child: ListView(padding: const EdgeInsets.fromLTRB(18, 16, 18, 24), children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(hour < 12 ? tr(lang, 'صباح الخير', 'Good morning') : tr(lang, 'مساء الخير', 'Good evening'), style: const TextStyle(color: GM.muted, fontSize: 13)),
              Text(me?.displayName ?? '', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
            ]),
          ),
          const CommunityButton(),
          IconButton.filledTonal(
            tooltip: tr(lang, 'الإشعارات', 'Notifications'),
            style: IconButton.styleFrom(backgroundColor: GM.surface),
            icon: Badge(isLabelVisible: unreadNotes > 0, label: Text('$unreadNotes'), child: const Icon(Icons.notifications_outlined)),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NotificationsScreen())),
          ),
        ]),
        const SizedBox(height: 14),
        _TodayCard(onTrain: onTrain),
        const MyHabitsCard(),
        const SizedBox(height: 12),
        AsyncView(
          ref.watch(summaryProvider(null)),
          builder: (s) => Row(children: [
            Expanded(child: Metric(tr(lang, 'تمارين', 'Workouts'), '${s.workouts}', note: tr(lang, 'آخر 8 أسابيع', 'last 8 weeks'))),
            const SizedBox(width: 10),
            Expanded(child: Metric(tr(lang, 'الحجم', 'Volume'), '${(s.volumeKg / 1000).toStringAsFixed(1)} ${tr(lang, 'طن', 't')}')),
            const SizedBox(width: 10),
            Expanded(child: Metric(tr(lang, 'سلسلة', 'Streak'), tr(lang, '${s.streakWeeks} أسبوع', '${s.streakWeeks} wk'), note: tr(lang, 'استمر', 'keep going'), noteColor: GM.good)),
          ]),
        ),
        const SizedBox(height: 12),
        GridView.count(
          crossAxisCount: 4,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 0.9,
          children: [
            _Shortcut(Icons.sports, tr(lang, 'كوتش', 'Coach'), badge: unreadChat, page: const _Page(child: CoachingTab())),
            _Shortcut(Icons.show_chart, tr(lang, 'تقدّمي', 'Progress'), page: const _Page(child: ProgressScreen())),
            _Shortcut(Icons.shopping_bag_outlined, tr(lang, 'مكمّلات', 'Supplements'), page: const ShopScreen()),
            _Shortcut(Icons.groups_outlined, tr(lang, 'المجتمع', 'Community'), page: const CommunityScreen()),
          ],
        ),
        Heading(tr(lang, 'أقرب جيمات ليك', 'Gyms near you'), action: tr(lang, 'الكل', 'All'), onAction: onSeeGyms),
        const _NearbyGyms(),
      ]),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(), body: child);
}

class _Shortcut extends StatelessWidget {
  const _Shortcut(this.icon, this.label, {required this.page, this.badge = 0});
  final IconData icon;
  final String label;
  final Widget page;
  final int badge;
  @override
  Widget build(BuildContext context) => Panel(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page)),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Badge(isLabelVisible: badge > 0, label: Text('$badge'), child: Icon(icon, color: GM.accent)),
          const SizedBox(height: 6),
          Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      );
}

class _TodayCard extends ConsumerWidget {
  const _TodayCard({this.onTrain});
  final VoidCallback? onTrain;

  Future<void> _formCheck(BuildContext context, String lang) async {
    final movements = {
      TrackedMovement.squat: tr(lang, 'سكوات', 'Squat'),
      TrackedMovement.pushUp: tr(lang, 'ضغط', 'Push-up'),
      TrackedMovement.lunge: tr(lang, 'لانجز', 'Lunge'),
      TrackedMovement.bicepCurl: tr(lang, 'بايسبس', 'Biceps curl'),
      TrackedMovement.shoulderPress: tr(lang, 'ضغط أكتاف', 'Shoulder press'),
      TrackedMovement.lateralRaise: tr(lang, 'رفرفة جانبي', 'Lateral raise'),
    };
    final picked = await showModalBottomSheet<TrackedMovement>(
      context: context,
      backgroundColor: GM.surface,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(padding: const EdgeInsets.all(16), child: Text(tr(lang, 'صحح أداءك: اختار التمرين', 'Form check: pick an exercise'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16))),
          for (final e in movements.entries) ListTile(leading: const Icon(Icons.videocam_outlined), title: Text(e.value), onTap: () => Navigator.pop(ctx, e.key)),
        ]),
      ),
    );
    if (picked == null || !context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => CameraTrackerScreen(exercise: Exercise(id: picked.name, nameEn: movements[picked]!, nameAr: movements[picked]!, muscle: '', tracked: picked)),
    ));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final program = ref.watch(activeProgramProvider).value;
    final day = program?.days.firstOrNull;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(color: GM.accent, borderRadius: BorderRadius.circular(22)),
      child: DefaultTextStyle(
        style: const TextStyle(color: GM.onAccent),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(program == null ? tr(lang, 'مفيش برنامج لسه', 'No program yet') : tr(lang, 'تمرين النهارده', "Today's workout"),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: GM.onAccent)),
            ),
            if (program?.source == 'coach') Pill(tr(lang, 'من الكوتش', 'From your coach'), fg: GM.onAccent, bg: const Color(0x1F0D1014)),
          ]),
          const SizedBox(height: 6),
          Text(day?.title(lang) ?? tr(lang, 'اختار برنامج جاهز وابدأ', 'Pick a ready-made program'),
              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: GM.onAccent, height: 1.2)),
          if (day != null)
            Text('${program!.title(lang)} · ${tr(lang, '${day.exercises.length} تمارين', '${day.exercises.length} exercises')}',
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: GM.onAccent)),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: GM.onAccent, foregroundColor: GM.text, minimumSize: const Size.fromHeight(46)),
                onPressed: day == null
                    ? onTrain
                    : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WorkoutScreen(program: program!, day: day))),
                child: Text(day == null ? tr(lang, 'اختار برنامج', 'Choose a program') : tr(lang, 'ابدأ التمرين', 'Start workout')),
              ),
            ),
            if (!kIsWeb) ...[
              const SizedBox(width: 8),
              TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: GM.onAccent, backgroundColor: const Color(0x1F0D1014), minimumSize: const Size(0, 46),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                onPressed: () => _formCheck(context, lang),
                icon: const Icon(Icons.videocam_outlined, size: 18),
                label: Text(tr(lang, 'صحح أدائي', 'Form check'), style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
            ],
          ]),
        ]),
      ),
    );
  }
}

class _NearbyGyms extends ConsumerWidget {
  const _NearbyGyms();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final pos = ref.watch(positionProvider);
    if (pos.isLoading) return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
    final key = (lat: pos.value?.$1, lng: pos.value?.$2, q: '');
    return AsyncView(
      ref.watch(discoverGymsProvider(key)),
      builder: (list) => list.isEmpty
          ? Text(tr(lang, 'مفيش جيمات على GymMate قريبة منك لسه', 'No GymMate gyms near you yet'), style: const TextStyle(color: GM.muted))
          : Column(children: [for (final g in list.take(3)) Padding(padding: const EdgeInsets.only(bottom: 10), child: GymCardTile(gym: g))]),
    );
  }
}
