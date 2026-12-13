import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/providers.dart';
import '../../core/l10n/strings.dart';
import '../../core/models/coach.dart';

String packageTypeLabel(S s, PackageType t) => switch (t) {
      PackageType.monthly => s.monthly,
      PackageType.quarterly => s.quarterly,
      PackageType.session => s.session,
    };

/// Public coach profile with packages, reviews and checkout via Paymob.
class CoachProfileScreen extends ConsumerStatefulWidget {
  const CoachProfileScreen({super.key, required this.coachId});
  final String coachId;
  @override
  ConsumerState<CoachProfileScreen> createState() => _CoachProfileScreenState();
}

class _CoachProfileScreenState extends ConsumerState<CoachProfileScreen> {
  String? _busyPackage;

  Future<void> _subscribe(CoachPackage p) async {
    final s = ref.read(stringsProvider);
    setState(() => _busyPackage = p.id);
    try {
      final r = await ref.read(coachRepoProvider).startCheckout(widget.coachId, p.id);
      await launchUrl(r.checkoutUrl, mode: LaunchMode.inAppBrowserView);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s.paymentPending)));
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s.paymentFailed)));
    } finally {
      if (mounted) setState(() => _busyPackage = null);
    }
  }

  Future<void> _rate(CoachProfile coach) async {
    final s = ref.read(stringsProvider);
    var rating = 5;
    final text = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(s.rateCoach),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              for (var i = 1; i <= 5; i++)
                IconButton(
                  icon: Icon(i <= rating ? Icons.star : Icons.star_border, color: Colors.amber),
                  onPressed: () => setLocal(() => rating = i),
                ),
            ]),
            TextField(controller: text, maxLength: 500, maxLines: 3, decoration: InputDecoration(hintText: s.writeReview)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.cancel)),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(s.save)),
          ],
        ),
      ),
    );
    if (ok == true) {
      final uid = ref.read(authRepoProvider).currentUser!.uid;
      final name = ref.read(profileProvider).value?.name ?? '';
      await ref.read(coachRepoProvider).submitReview(coach.uid, uid, name, rating, text.text.trim());
    }
    text.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(stringsProvider);
    final coach = ref.watch(coachProvider(widget.coachId)).value;
    final repo = ref.watch(coachRepoProvider);
    final mySubs = (ref.watch(mySubscriptionsProvider).value ?? const [])
        .where((x) => x.coachId == widget.coachId && x.status != SubscriptionStatus.pending)
        .toList();
    final now = DateTime.now();
    final isActive = mySubs.any((x) => x.status == SubscriptionStatus.active && (x.endDate?.isAfter(now) ?? false));
    final pending = (ref.watch(mySubscriptionsProvider).value ?? const [])
        .any((x) => x.coachId == widget.coachId && x.status == SubscriptionStatus.pending);

    if (coach == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));

    return Scaffold(
      appBar: AppBar(title: Text(coach.displayName)),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Row(children: [
          CircleAvatar(radius: 32, child: Text(coach.displayName.isEmpty ? '?' : coach.displayName.characters.first, style: const TextStyle(fontSize: 28))),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(coach.displayName, style: Theme.of(context).textTheme.titleLarge),
              Text('${s.yearsExp(coach.yearsExperience)}${coach.city.isEmpty ? '' : ' · ${coach.city}'}'),
              if (coach.ratingCount > 0)
                Row(children: [
                  const Icon(Icons.star, color: Colors.amber, size: 18),
                  Text(' ${coach.ratingAvg.toStringAsFixed(1)} · ${s.reviewsCount(coach.ratingCount)}'),
                ]),
            ]),
          ),
        ]),
        const SizedBox(height: 12),
        Wrap(spacing: 6, runSpacing: 6, children: [for (final sp in coach.specialties) Chip(label: Text(sp))]),
        const SizedBox(height: 8),
        Text(coach.bio),
        const SizedBox(height: 20),
        Text(s.packages, style: Theme.of(context).textTheme.titleMedium),
        if (pending) Padding(padding: const EdgeInsets.only(top: 6), child: Text(s.paymentPending, style: const TextStyle(color: Colors.amber))),
        StreamBuilder<List<CoachPackage>>(
          stream: repo.watchPackages(widget.coachId, activeOnly: true),
          builder: (context, snap) => Column(children: [
            for (final p in snap.data ?? const <CoachPackage>[])
              Card(
                child: ListTile(
                  title: Text(p.name),
                  subtitle: Text([packageTypeLabel(s, p.type), if (p.description.isNotEmpty) p.description].join('\n')),
                  isThreeLine: p.description.isNotEmpty,
                  trailing: isActive
                      ? Chip(label: Text(s.subscribed))
                      : FilledButton(
                          onPressed: _busyPackage == null ? () => _subscribe(p) : null,
                          child: _busyPackage == p.id
                              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                              : Text('${p.price.toStringAsFixed(0)} EGP'),
                        ),
                ),
              ),
          ]),
        ),
        const SizedBox(height: 20),
        Row(children: [
          Expanded(child: Text(s.reviews, style: Theme.of(context).textTheme.titleMedium)),
          if (mySubs.isNotEmpty) TextButton.icon(onPressed: () => _rate(coach), icon: const Icon(Icons.star), label: Text(s.rateCoach)),
        ]),
        StreamBuilder<List<Review>>(
          stream: repo.watchReviews(widget.coachId),
          builder: (context, snap) => Column(children: [
            for (final r in snap.data ?? const <Review>[])
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Row(children: [
                  Text(r.clientName),
                  const SizedBox(width: 8),
                  for (var i = 0; i < r.rating; i++) const Icon(Icons.star, color: Colors.amber, size: 14),
                ]),
                subtitle: r.text.isEmpty ? null : Text(r.text),
              ),
          ]),
        ),
      ]),
    );
  }
}
