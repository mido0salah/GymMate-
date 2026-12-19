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
import '../api/models.dart';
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
              Text(tr(lang, 'أهلاً ${me?.displayName ?? ''}،', 'HELLO ${(me?.displayName ?? '').toUpperCase()},'),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900, height: 1.15)),
              Text(hour < 12 ? tr(lang, 'صباح الخير.', 'Good morning.') : tr(lang, 'مساء الخير.', 'Good evening.'), style: const TextStyle(color: GM.muted, fontSize: 13)),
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
        Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 10),
          child: Row(children: [
            Expanded(child: Text(tr(lang, 'خطة تمرين النهارده', 'Today Workout Plan'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
            Text(_shortDate(DateTime.now(), lang), style: const TextStyle(color: GM.accent, fontSize: 13, fontWeight: FontWeight.w800)),
          ]),
        ),
        _TodayCard(onTrain: onTrain),
        const MyHabitsCard(),
        _Categories(onTrain: onTrain),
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
    final minutes = day == null
        ? 0
        : (day.exercises.fold<int>(0, (t, e) => t + e.sets * (45 + (e.restSeconds ?? 90))) / 60).round();
    final open = day == null ? onTrain : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WorkoutScreen(program: program!, day: day)));
    return Material(
      color: GM.surface,
      borderRadius: BorderRadius.circular(22),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: open,
        child: Stack(children: [
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [Color(0xFF34382A), Color(0xFF1B1B1B)]),
              ),
            ),
          ),
          PositionedDirectional(
            top: -10,
            end: -24,
            child: Transform.rotate(angle: -0.5, child: Icon(Icons.fitness_center, size: 150, color: GM.accent.withValues(alpha: 0.10))),
          ),
          Padding(
            padding: const EdgeInsets.all(18),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (program?.source == 'coach') ...[
                Pill(tr(lang, 'من الكوتش', 'From your coach'), fg: GM.onAccent, bg: GM.accent),
                const SizedBox(height: 8),
              ],
              Text(day?.title(lang) ?? tr(lang, 'مفيش برنامج لسه', 'No program yet'),
                  style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900, height: 1.2)),
              const SizedBox(height: 2),
              Text(program == null ? tr(lang, 'اختار برنامج جاهز وابدأ', 'Pick a ready-made program') : program.title(lang),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: GM.accent)),
              if (day != null) ...[
                const SizedBox(height: 10),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  _InfoChip(Icons.timer_outlined, tr(lang, '~$minutes دقيقة', '~$minutes min')),
                  _InfoChip(Icons.format_list_numbered, tr(lang, '${day.exercises.length} تمارين', '${day.exercises.length} exercises')),
                ]),
              ],
              const SizedBox(height: 14),
              Row(children: [
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                    onPressed: open,
                    child: Text(day == null ? tr(lang, 'اختار برنامج', 'Choose a program') : tr(lang, 'ابدأ التمرين', 'Start workout')),
                  ),
                ),
                if (!kIsWeb) ...[
                  const SizedBox(width: 8),
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: GM.text, backgroundColor: GM.surfaceHigh, minimumSize: const Size(0, 46),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
                    onPressed: () => _formCheck(context, lang),
                    icon: const Icon(Icons.videocam_outlined, size: 18),
                    label: Text(tr(lang, 'صحح أدائي', 'Form check'), style: const TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ],
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// A small dark capsule with an icon, like "60 min" on the workout card.
class _InfoChip extends StatelessWidget {
  const _InfoChip(this.icon, this.text);
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(color: const Color(0xCC131313), borderRadius: BorderRadius.circular(99), border: Border.all(color: GM.border)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 14, color: GM.accent),
          const SizedBox(width: 4),
          Text(text, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        ]),
      );
}

String _shortDate(DateTime d, String lang) {
  const en = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const ar = ['الاتنين', 'التلات', 'الأربع', 'الخميس', 'الجمعة', 'السبت', 'الحد'];
  const enM = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  const arM = ['يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو', 'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر'];
  return lang == 'ar' ? '${ar[d.weekday - 1]} ${d.day} ${arM[d.month - 1]}' : '${en[d.weekday - 1]} ${d.day} ${enM[d.month - 1]}';
}

/// Ready-made programs by level: Beginner, Intermediate, Advanced.
class _Categories extends ConsumerStatefulWidget {
  const _Categories({this.onTrain});
  final VoidCallback? onTrain;
  @override
  ConsumerState<_Categories> createState() => _CategoriesState();
}

class _CategoriesState extends ConsumerState<_Categories> {
  String _level = 'beginner';

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final levels = [
      ('beginner', tr(lang, 'مبتدئ', 'Beginner')),
      ('intermediate', tr(lang, 'متوسط', 'Intermediate')),
      ('advanced', tr(lang, 'متقدم', 'Advanced')),
    ];
    final templates = ref.watch(templatesProvider).value ?? const <Program>[];
    final shown = templates.where((t) => t.level == _level).toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Heading(tr(lang, 'أنواع التمارين', 'Workout Categories'), action: tr(lang, 'عرض الكل', 'See All'), onAction: widget.onTrain),
      Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: GM.surface, borderRadius: BorderRadius.circular(99)),
        child: Row(children: [
          for (final l in levels)
            Expanded(
              child: GestureDetector(
                onTap: () => setState(() => _level = l.$1),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  decoration: BoxDecoration(color: _level == l.$1 ? GM.accent : Colors.transparent, borderRadius: BorderRadius.circular(99)),
                  child: Text(l.$2,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: _level == l.$1 ? GM.onAccent : GM.muted)),
                ),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 12),
      if (shown.isEmpty)
        Text(tr(lang, 'مفيش برامج جاهزة للمستوى ده لسه', 'No ready-made programs for this level yet'), style: const TextStyle(color: GM.muted))
      else
        SizedBox(
          height: 130,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: shown.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, i) => _CategoryCard(program: shown[i], lang: lang, onTap: widget.onTrain),
          ),
        ),
    ]);
  }
}

class _CategoryCard extends StatelessWidget {
  const _CategoryCard({required this.program, required this.lang, this.onTap});
  final Program program;
  final String lang;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => SizedBox(
        width: 210,
        child: Material(
          color: GM.surface,
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Stack(children: [
              const Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Color(0xFF2A2D33), Color(0xFF161616)])),
                ),
              ),
              PositionedDirectional(top: 6, end: 6, child: Icon(Icons.sports_gymnastics, size: 70, color: GM.text.withValues(alpha: 0.08))),
              Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.end, children: [
                  Text(program.title(lang), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 2),
                  Text(tr(lang, '${program.dayCount} أيام في الأسبوع', '${program.dayCount} days a week'),
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: GM.accent)),
                ]),
              ),
            ]),
          ),
        ),
      );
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
