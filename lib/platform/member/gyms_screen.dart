import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../gym/my_gym_screen.dart';
import '../location.dart';
import '../payments/payments.dart' show OnlinePlansSheet, urlOpenerProvider;
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

String crowdLabel(String level, String lang) => switch (level) {
      'busy' => tr(lang, 'زحمة', 'Busy'),
      'moderate' => tr(lang, 'متوسط', 'Moderate'),
      _ => tr(lang, 'هادي دلوقتي', 'Quiet now'),
    };

(Color, Color) crowdColors(String level) => switch (level) {
      'busy' => (GM.warn, GM.warnBg),
      'moderate' => (const Color(0xFFFFD166), const Color(0xFF332B12)),
      _ => (GM.good, GM.goodBg),
    };

/// "450 ج" or "450 EGP", with piasters only when there are some.
String gymPrice(num v, String lang) => '${v % 1 == 0 ? v.toInt() : v.toStringAsFixed(2)} ${tr(lang, 'ج', 'EGP')}';

/// "20% off" or "300 EGP off".
String offerLabel(Map<String, dynamic> o, String lang) {
  final v = o['value'] as num;
  final n = v % 1 == 0 ? '${v.toInt()}' : v.toStringAsFixed(2);
  return o['kind'] == 'percent' ? tr(lang, 'خصم $n%', '$n% off') : tr(lang, 'خصم ${gymPrice(v, lang)}', '${gymPrice(v, lang)} off');
}

/// "until 31 Dec", or nothing for an offer with no end date.
String offerUntil(String? endsOn, String lang) =>
    endsOn == null ? '' : tr(lang, 'لحد ${DateFormat.MMMd(lang).format(DateTime.parse(endsOn))}', 'until ${DateFormat.MMMd(lang).format(DateTime.parse(endsOn))}');

String distanceLabel(int m, String lang) => m < 1000 ? tr(lang, '$m متر', '$m m') : tr(lang, '${(m / 1000).toStringAsFixed(1)} كم', '${(m / 1000).toStringAsFixed(1)} km');

/// Opens the branch in the phone's maps app.
Future<void> openInMaps(WidgetRef ref, GymCard g) {
  final q = g.latitude != null ? '${g.latitude},${g.longitude}' : Uri.encodeComponent('${g.gymName} ${g.address} ${g.city}');
  return ref.read(urlOpenerProvider)(Uri.parse('https://www.google.com/maps/search/?api=1&query=$q'));
}

/// Gyms near the member: photos, prices and offers, distance and how busy each is now.
class GymsScreen extends ConsumerStatefulWidget {
  const GymsScreen({super.key});
  @override
  ConsumerState<GymsScreen> createState() => _GymsScreenState();
}

class _GymsScreenState extends ConsumerState<GymsScreen> {
  final _search = TextEditingController();
  String _q = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final pos = ref.watch(positionProvider);
    final here = pos.value;
    final key = (lat: here?.$1, lng: here?.$2, q: _q);
    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(positionProvider);
        ref.invalidate(discoverGymsProvider);
      },
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 24), children: [
        Row(children: [
          Expanded(child: Text(tr(lang, 'جيمات', 'Gyms'), style: Theme.of(context).textTheme.headlineSmall)),
          OutlinedButton.icon(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MyGymScreen())),
            icon: const Icon(Icons.qr_code_2, size: 18),
            label: Text(tr(lang, 'الجيم بتاعي', 'My gym')),
          ),
        ]),
        const SizedBox(height: 12),
        TextField(
          controller: _search,
          textInputAction: TextInputAction.search,
          onSubmitted: (v) => setState(() => _q = v.trim()),
          decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: tr(lang, 'دوّر باسم الجيم أو المنطقة', 'Search by gym or area')),
        ),
        if (!pos.isLoading && here == null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(tr(lang, 'شغّل اللوكيشن عشان نرتبلك الأقرب الأول.', 'Turn on location to see the nearest first.'), style: const TextStyle(color: GM.faint, fontSize: 13)),
          ),
        const SizedBox(height: 8),
        if (pos.isLoading)
          const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
        else
          AsyncView(
            ref.watch(discoverGymsProvider(key)),
            onRetry: () => ref.invalidate(discoverGymsProvider(key)),
            builder: (list) => list.isEmpty
                ? Padding(padding: const EdgeInsets.all(32), child: Center(child: Text(tr(lang, 'مفيش جيمات هنا لسه', 'No gyms here yet'))))
                : Column(children: [for (final g in list) Padding(padding: const EdgeInsets.only(bottom: 10), child: GymCardTile(gym: g))]),
          ),
      ]),
    );
  }
}

class _Photo extends StatelessWidget {
  const _Photo(this.url, {this.width, this.height = 92});
  final String? url;
  final double? width;
  final double height;
  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Container(
          width: width,
          height: height,
          color: GM.surfaceHigh,
          child: url == null
              ? const Icon(Icons.fitness_center, color: GM.faint)
              : Image.network(url!, fit: BoxFit.cover, errorBuilder: (_, _, _) => const Icon(Icons.fitness_center, color: GM.faint)),
        ),
      );
}

class GymCardTile extends ConsumerWidget {
  const GymCardTile({super.key, required this.gym});
  final GymCard gym;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final (fg, bg) = crowdColors(gym.crowdLevel);
    final info = [
      if (gym.distanceM != null) distanceLabel(gym.distanceM!, lang),
      if (gym.fromPrice != null) tr(lang, 'من ${gymPrice(gym.fromPrice!, lang)}', 'from ${gymPrice(gym.fromPrice!, lang)}'),
      if (gym.distanceM == null && gym.city.isNotEmpty) gym.city,
    ].join(' · ');
    return Panel(
      padding: const EdgeInsets.all(10),
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => GymDetailScreen(gym: gym))),
      child: Row(children: [
        _Photo(gym.photoUrls.firstOrNull, width: 92),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(gym.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800), maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 2),
            Text(info, style: const TextStyle(fontSize: 12, color: GM.muted)),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Pill(crowdLabel(gym.crowdLevel, lang), fg: fg, bg: bg),
              if (gym.offers.isNotEmpty) Pill(tr(lang, 'عرض: ${offerLabel(gym.offers.first, lang)}', 'Offer: ${offerLabel(gym.offers.first, lang)}'), fg: GM.onAccent, bg: GM.accent),
              Text(tr(lang, '${gym.inside} جوه', '${gym.inside} inside'), style: const TextStyle(fontSize: 12, color: GM.faint)),
            ]),
          ]),
        ),
      ]),
    );
  }
}

class GymDetailScreen extends ConsumerWidget {
  const GymDetailScreen({super.key, required this.gym});
  final GymCard gym;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final (fg, bg) = crowdColors(gym.crowdLevel);
    return Scaffold(
      appBar: AppBar(title: Text(gym.gymName)),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (gym.photoUrls.isEmpty)
          const _Photo(null, height: 180)
        else
          SizedBox(
            height: 200,
            child: PageView(children: [for (final u in gym.photoUrls) Padding(padding: const EdgeInsets.symmetric(horizontal: 2), child: _Photo(u, height: 200))]),
          ),
        const SizedBox(height: 14),
        Text(gym.title, style: Theme.of(context).textTheme.titleLarge),
        if (gym.address.isNotEmpty || gym.city.isNotEmpty)
          Text([gym.address, gym.city].where((s) => s.isNotEmpty).join('، '), style: const TextStyle(color: GM.muted)),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Pill(crowdLabel(gym.crowdLevel, lang), fg: fg, bg: bg),
          Text(tr(lang, '${gym.inside} جوه دلوقتي', '${gym.inside} inside now'), style: const TextStyle(color: GM.faint)),
          if (gym.distanceM != null) Text('· ${distanceLabel(gym.distanceM!, lang)}', style: const TextStyle(color: GM.muted)),
        ]),
        const SizedBox(height: 14),
        OutlinedButton.icon(onPressed: () => openInMaps(ref, gym), icon: const Icon(Icons.map_outlined), label: Text(tr(lang, 'افتح على الخريطة', 'Open in maps'))),
        if (gym.offers.isNotEmpty) ...[
          Heading(tr(lang, 'العروض', 'Offers')),
          for (final o in gym.offers) _OfferCard(offer: o, plans: gym.plans),
        ],
        Heading(tr(lang, 'الاشتراكات', 'Memberships')),
        if (gym.plans.isEmpty) Text(tr(lang, 'الأسعار عند الريسبشن', 'Ask the front desk for prices'), style: const TextStyle(color: GM.muted)),
        for (final p in gym.plans)
          Card(
            child: ListTile(
              title: Text((lang == 'ar' ? p['nameAr'] : p['nameEn']) as String, style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text([
                tr(lang, '${p['durationDays']} يوم', '${p['durationDays']} days'),
                if (p['offerName'] != null) p['offerName'] as String,
              ].join(' · ')),
              trailing: p['offerPrice'] == null
                  ? Text(gymPrice(p['price'] as num, lang), style: const TextStyle(fontWeight: FontWeight.w800, color: GM.accent, fontSize: 16))
                  : Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                      Text(gymPrice(p['price'] as num, lang), style: const TextStyle(decoration: TextDecoration.lineThrough, color: GM.faint, fontSize: 12)),
                      Text(
                        p['offerPrice'] == 0 ? tr(lang, 'ببلاش', 'Free') : gymPrice(p['offerPrice'] as num, lang),
                        style: const TextStyle(fontWeight: FontWeight.w800, color: GM.accent, fontSize: 16),
                      ),
                    ]),
            ),
          ),
        const SizedBox(height: 14),
        if (gym.sellsOnline) ...[
          FilledButton.icon(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => OnlinePlansSheet(gymId: gym.gymId, gymName: gym.gymName))),
            icon: const Icon(Icons.shopping_bag_outlined),
            label: Text(tr(lang, 'اشترك أونلاين', 'Join online')),
          ),
          const SizedBox(height: 10),
        ],
        Panel(
          child: Row(children: [
            const Icon(Icons.info_outline, color: GM.muted),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                gym.sellsOnline
                    ? tr(lang, 'أو اشترك من الريسبشن، وهتاخد كود تربط بيه اشتراكك من "الجيم بتاعي".', 'Or join at the front desk; they give you a code to link it in "My gym".')
                    : tr(lang, 'اشترك من الريسبشن، وهتاخد كود تربط بيه اشتراكك من "الجيم بتاعي".', 'Join at the front desk; they give you a code to link it in "My gym".'),
                style: const TextStyle(color: GM.muted),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}

/// One of the gym's open offers: what it takes off, which plans, and until when.
class _OfferCard extends ConsumerWidget {
  const _OfferCard({required this.offer, required this.plans});
  final Map<String, dynamic> offer;
  final List<Map<String, dynamic>> plans;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final ids = [for (final id in offer['planIds'] as List? ?? const []) id as String];
    final names = [
      for (final p in plans)
        if (ids.contains(p['id'])) (lang == 'ar' ? p['nameAr'] : p['nameEn']) as String,
    ];
    final detail = [
      offerLabel(offer, lang),
      if (ids.isEmpty) tr(lang, 'على كل الاشتراكات', 'on every plan') else if (names.isNotEmpty) tr(lang, 'على ${names.join('، ')}', 'on ${names.join(', ')}'),
      offerUntil(offer['endsOn'] as String?, lang),
    ].where((x) => x.isNotEmpty).join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Panel(
        child: Row(children: [
          const Icon(Icons.local_offer_outlined, color: GM.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(offer['name'] as String, style: const TextStyle(fontWeight: FontWeight.w800)),
              const SizedBox(height: 2),
              Text(detail, style: const TextStyle(color: GM.muted, fontSize: 13)),
            ]),
          ),
        ]),
      ),
    );
  }
}
