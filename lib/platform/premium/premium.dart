import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../payments/payments.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

// GymMate Premium for members: 30 days at a time, paid to GymMate, with
// higher daily AI limits (programs, meal plans, food photos, questions).

final premiumProvider = FutureProvider<Map<String, dynamic>>((ref) async {
  return await ref.watch(apiProvider).get('/me/premium') as Map<String, dynamic>;
});

/// A card for the profile tab: shown only when Premium is sold or the member has it.
class PremiumCard extends ConsumerWidget {
  const PremiumCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final p = ref.watch(premiumProvider).value;
    if (p == null || (p['available'] != true && p['activeUntil'] == null)) return const SizedBox.shrink();
    final until = p['activeUntil'] as String?;
    return Card(
      child: ListTile(
        leading: const Icon(Icons.workspace_premium, color: GM.good),
        title: Text(until != null ? tr(lang, 'GymMate Premium شغّال', 'GymMate Premium is on') : tr(lang, 'GymMate Premium', 'GymMate Premium')),
        subtitle: Text(until != null ? tr(lang, 'لحد $until', 'Until $until') : tr(lang, 'استخدام أكتر للذكاء الاصطناعي كل يوم', 'More AI every day')),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PremiumScreen())),
      ),
    );
  }
}

class PremiumScreen extends ConsumerWidget {
  const PremiumScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('GymMate Premium')),
      body: AsyncView(
        ref.watch(premiumProvider),
        onRetry: () => ref.invalidate(premiumProvider),
        builder: (p) {
          final until = p['activeUntil'] as String?;
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const Icon(Icons.workspace_premium, size: 56, color: GM.good),
              const SizedBox(height: 12),
              Text(
                tr(lang, 'برنامجك وأكلك وأسئلتك مع الـ AI من غير ما تخلص بدري.', 'Your programs, meals and questions with AI, without running out early.'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(tr(lang, 'مجاناً: ${p['freeAiDailyLimit']} مرة في اليوم لكل خدمة AI', 'Free: ${p['freeAiDailyLimit']} times a day for each AI feature')),
                    const SizedBox(height: 4),
                    Text(
                      tr(lang, 'Premium: ${p['aiDailyLimit']} مرة في اليوم لكل خدمة', 'Premium: ${p['aiDailyLimit']} times a day for each feature'),
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              if (until != null)
                Text(
                  tr(lang, 'عندك Premium لحد $until', 'You have Premium until $until'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: GM.good, fontWeight: FontWeight.w700),
                ),
              if (p['available'] == true) ...[
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () async {
                    final o = await buy(context, ref, kind: 'premium', itemId: '');
                    if (o?.status == 'paid') ref.invalidate(premiumProvider);
                  },
                  child: Text(
                    until != null
                        ? tr(lang, 'مدّ ${p['days']} يوم بـ ${egp(p['price'] as num, lang)}', 'Add ${p['days']} days for ${egp(p['price'] as num, lang)}')
                        : tr(lang, 'اشترك ${p['days']} يوم بـ ${egp(p['price'] as num, lang)}', 'Get ${p['days']} days for ${egp(p['price'] as num, lang)}'),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  tr(lang, 'مش بيتجدد لوحده. تدفع كل مرة بنفسك.', "It doesn't renew by itself: you pay each time."),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: GM.muted),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
