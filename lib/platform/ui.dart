import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'api/api_client.dart';
import 'state.dart';

/// Current UI language: the profile's, Arabic until it loads.
final langProvider = Provider<String>((ref) => ref.watch(meProvider).value?.language ?? 'ar');

/// Picks the Arabic or English text.
String tr(String lang, String ar, String en) => lang == 'ar' ? ar : en;

extension LangRef on WidgetRef {
  String t(String ar, String en) => tr(watch(langProvider), ar, en);
}

String errorText(Object e, String lang) {
  if (e is ApiException) {
    if (e.code == 'update_required') return tr(lang, 'حدّث GymMate من المتجر عشان تكمل.', 'Update GymMate from the store to keep using it.');
    if (e.isNetwork) return tr(lang, 'مش قادر أوصل للسيرفر. اتأكد إن الموبايل والكمبيوتر على نفس الواي فاي.', "Can't reach the server. Check the phone and computer are on the same Wi-Fi.");
    return e.message;
  }
  return '$e';
}

/// Loading / error / data for an [AsyncValue], with pull-to-retry on error.
class AsyncView<T> extends ConsumerWidget {
  const AsyncView(this.value, {super.key, required this.builder, this.onRetry});
  final AsyncValue<T> value;
  final Widget Function(T data) builder;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return value.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: true,
      data: builder,
      loading: () => const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())),
      error: (e, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.cloud_off, size: 40),
            const SizedBox(height: 12),
            Text(errorText(e, ref.watch(langProvider)), textAlign: TextAlign.center),
            if (onRetry != null) ...[
              const SizedBox(height: 12),
              OutlinedButton(onPressed: onRetry, child: Text(ref.t('حاول تاني', 'Try again'))),
            ],
          ]),
        ),
      ),
    );
  }
}

void showError(BuildContext context, WidgetRef ref, Object e) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(errorText(e, ref.read(langProvider)))));
}

void toast(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 8),
        child: Row(children: [
          Expanded(child: Text(text, style: Theme.of(context).textTheme.titleMedium)),
          ?trailing,
        ]),
      );
}

class StatTile extends StatelessWidget {
  const StatTile(this.label, this.value, {super.key});
  final String label;
  final String value;
  @override
  Widget build(BuildContext context) => Expanded(
        child: Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
            child: Column(children: [
              Text(value, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 4),
              Text(label, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
        ),
      );
}

String fmtKg(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

String specialtyName(String s, String lang) => switch (s) {
      'fat_loss' => tr(lang, 'تخسيس', 'Fat loss'),
      'muscle_gain' => tr(lang, 'تضخيم', 'Muscle gain'),
      'strength' => tr(lang, 'قوة', 'Strength'),
      'powerlifting' => tr(lang, 'باورليفتنج', 'Powerlifting'),
      'bodybuilding' => tr(lang, 'كمال أجسام', 'Bodybuilding'),
      'women' => tr(lang, 'تمرين ستات', "Women's training"),
      'nutrition' => tr(lang, 'تغذية', 'Nutrition'),
      'rehab' => tr(lang, 'تأهيل', 'Rehab'),
      'calisthenics' => tr(lang, 'كاليسثنكس', 'Calisthenics'),
      'endurance' => tr(lang, 'تحمّل', 'Endurance'),
      'beginners' => tr(lang, 'مبتدئين', 'Beginners'),
      'seniors' => tr(lang, 'كبار السن', 'Seniors'),
      _ => s,
    };

const specialtyCodes = ['fat_loss', 'muscle_gain', 'strength', 'powerlifting', 'bodybuilding', 'women', 'nutrition', 'rehab', 'calisthenics', 'endurance', 'beginners', 'seniors'];

String recordKindName(String k, String lang) => switch (k) {
      'max_weight' => tr(lang, 'أتقل وزن', 'Top weight'),
      'estimated_1rm' => tr(lang, 'أقصى تكرار متوقع (1RM)', 'Estimated 1RM'),
      'max_reps' => tr(lang, 'أكتر عدّات', 'Most reps'),
      'max_volume' => tr(lang, 'أعلى حجم تمرين', 'Most volume'),
      _ => k,
    };
