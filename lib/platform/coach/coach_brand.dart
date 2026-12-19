import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'coach_desk.dart' show coachRosterProvider;

// Coach part 5: the coach's brand. The public page and its link, client
// reviews, and before/after transformations the client approves.

final coachBrandProvider = FutureProvider<Map<String, dynamic>>((ref) async => await ref.watch(apiProvider).get('/coach/brand') as Map<String, dynamic>);
final coachReviewsProvider = FutureProvider<Map<String, dynamic>>((ref) async => await ref.watch(apiProvider).get('/coach/reviews') as Map<String, dynamic>);
final coachTransformationsProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final r = await ref.watch(apiProvider).get('/coach/transformations') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});
final coachPublicBrandProvider = FutureProvider.family<Map<String, dynamic>, String>(
    (ref, coachId) async => await ref.watch(apiProvider).get('/coaches/$coachId/reviews') as Map<String, dynamic>);
final myReviewProvider = FutureProvider.family<Map<String, dynamic>, String>(
    (ref, linkId) async => await ref.watch(apiProvider).get('/me/coaches/$linkId/review') as Map<String, dynamic>);
final myTransformationsProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final r = await ref.watch(apiProvider).get('/me/transformations') as Map;
  return [for (final x in r['items'] as List) x as Map<String, dynamic>];
});

Widget starsRow(num rating, {double size = 16}) => Row(mainAxisSize: MainAxisSize.min, children: [
      for (var i = 1; i <= 5; i++) Icon(i <= rating.round() ? Icons.star_rounded : Icons.star_outline_rounded, size: size, color: const Color(0xFFFFC53D)),
    ]);

String transformationFacts(Map<String, dynamic> t, String lang) => [
      if (t['clientName'] != null) t['clientName'] as String,
      if (t['weeks'] != null) tr(lang, '${t['weeks']} أسبوع', '${t['weeks']} weeks'),
      if (t['weightChangeKg'] != null) '${(t['weightChangeKg'] as num) > 0 ? '+' : ''}${t['weightChangeKg']} ${tr(lang, 'كجم', 'kg')}',
    ].join(' · ');

/// Before and after side by side.
class BeforeAfter extends StatelessWidget {
  const BeforeAfter({super.key, required this.t, required this.lang});
  final Map<String, dynamic> t;
  final String lang;
  @override
  Widget build(BuildContext context) {
    Widget img(String? url, String label) => Expanded(
          child: Column(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: AspectRatio(
                aspectRatio: 3 / 4,
                child: url == null
                    ? Container(color: GM.surfaceHigh)
                    : Image.network(url, fit: BoxFit.cover, errorBuilder: (_, _, _) => Container(color: GM.surfaceHigh, child: const Icon(Icons.broken_image_outlined))),
              ),
            ),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 12, color: GM.muted)),
          ]),
        );
    return Row(children: [img(t['beforeUrl'] as String?, tr(lang, 'قبل', 'Before')), const SizedBox(width: 6), img(t['afterUrl'] as String?, tr(lang, 'بعد', 'After'))]);
  }
}

// ------------------------------------------------------- coach screen
void openBrand(BuildContext context) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BrandScreen()));

class BrandScreen extends ConsumerWidget {
  const BrandScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr(lang, 'صفحتي وسمعتي', 'My page and reputation')),
          bottom: TabBar(tabs: [
            Tab(text: tr(lang, 'اللينك', 'Link')),
            Tab(text: tr(lang, 'التحوّلات', 'Transformations')),
            Tab(text: tr(lang, 'التقييمات', 'Reviews')),
          ]),
        ),
        body: const TabBarView(children: [_LinkTab(), _TransformationsTab(), _ReviewsTab()]),
      ),
    );
  }
}

/// A card on the coach's profile tab that leads to the brand screen.
class BrandCard extends ConsumerWidget {
  const BrandCard({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final b = ref.watch(coachBrandProvider).value;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Panel(
        border: GM.accent,
        onTap: () => openBrand(context),
        child: Row(children: [
          const Icon(Icons.storefront_outlined, color: GM.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(lang, 'صفحتك العامة', 'Your public page'), style: const TextStyle(fontWeight: FontWeight.w800)),
              Text(b?['url'] as String? ?? tr(lang, 'اختار لينك تشاركه على السوشيال', 'Pick a link to share on social media'),
                  style: const TextStyle(color: GM.muted, fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis),
            ]),
          ),
          const Icon(Icons.chevron_left, color: GM.faint),
        ]),
      ),
    );
  }
}

Future<void> shareCoachPage(BuildContext context, WidgetRef ref, String url) async {
  final lang = ref.read(langProvider);
  final text = tr(lang, 'اتمرن معايا على GymMate 💪 شوف التحوّلات وآراء العملاء والباقات:\n$url', 'Train with me on GymMate 💪 Transformations, reviews and packages:\n$url');
  await showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: const Icon(Icons.chat_outlined, color: GM.good),
          title: Text(tr(lang, 'ابعته واتساب', 'Send on WhatsApp')),
          onTap: () {
            Navigator.pop(ctx);
            launchUrl(Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}'), mode: LaunchMode.externalApplication);
          },
        ),
        ListTile(
          leading: const Icon(Icons.copy),
          title: Text(tr(lang, 'انسخ اللينك (للبايو في إنستجرام وتيك توك)', 'Copy link (for your Instagram or TikTok bio)')),
          onTap: () {
            Clipboard.setData(ClipboardData(text: url));
            Navigator.pop(ctx);
            toast(context, tr(lang, 'اتنسخ', 'Copied'));
          },
        ),
        ListTile(
          leading: const Icon(Icons.open_in_new),
          title: Text(tr(lang, 'افتح الصفحة', 'Open the page')),
          onTap: () {
            Navigator.pop(ctx);
            launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
          },
        ),
      ]),
    ),
  );
}

class _LinkTab extends ConsumerStatefulWidget {
  const _LinkTab();
  @override
  ConsumerState<_LinkTab> createState() => _LinkTabState();
}

class _LinkTabState extends ConsumerState<_LinkTab> {
  final _slug = TextEditingController();
  final _ig = TextEditingController();
  final _wa = TextEditingController();
  bool _loaded = false, _busy = false;

  @override
  void dispose() {
    for (final c in [_slug, _ig, _wa]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final lang = ref.read(langProvider);
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).put('/coach/brand', {'slug': _slug.text.trim(), 'instagram': _ig.text.trim(), 'whatsapp': _wa.text.trim().replaceAll(' ', '')});
      ref.invalidate(coachBrandProvider);
      if (mounted) toast(context, tr(lang, 'اتحفظ', 'Saved'));
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(coachBrandProvider),
      onRetry: () => ref.invalidate(coachBrandProvider),
      builder: (b) {
        if (!_loaded) {
          _loaded = true;
          _slug.text = b['slug'] as String? ?? b['suggestedSlug'] as String;
          _ig.text = b['instagram'] as String;
          _wa.text = b['whatsapp'] as String;
        }
        final url = b['url'] as String?;
        return ListView(padding: const EdgeInsets.all(16), children: [
          Text(
            tr(lang, 'صفحة واحدة فيها بياناتك وباقاتك وتحوّلات عملائك وتقييماتهم. حط اللينك في البايو وابعته لأي حد بيسألك.',
                'One page with your details, packages, client transformations and reviews. Put the link in your bio and send it to anyone who asks.'),
            style: const TextStyle(color: GM.muted),
          ),
          if (url != null) ...[
            const SizedBox(height: 12),
            Panel(
              border: GM.accent,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(tr(lang, 'لينك صفحتك', 'Your page link'), style: const TextStyle(color: GM.muted, fontSize: 12)),
                SelectableText(url, style: const TextStyle(fontWeight: FontWeight.w800)),
                const SizedBox(height: 10),
                FilledButton.icon(onPressed: () => shareCoachPage(context, ref, url), icon: const Icon(Icons.share), label: Text(tr(lang, 'شارك صفحتك', 'Share your page'))),
              ]),
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _slug,
            maxLength: 30,
            decoration: InputDecoration(labelText: tr(lang, 'اللينك (حروف إنجليزي وأرقام وشرطة)', 'Link (English letters, numbers, dashes)'), prefixText: '/c/'),
          ),
          TextField(controller: _ig, maxLength: 30, decoration: InputDecoration(labelText: tr(lang, 'إنستجرام', 'Instagram'), prefixText: '@')),
          TextField(
            controller: _wa,
            keyboardType: TextInputType.phone,
            decoration: InputDecoration(labelText: tr(lang, 'رقم واتساب للعملاء الجداد', 'WhatsApp for new clients'), hintText: '+2010...'),
          ),
          const SizedBox(height: 16),
          FilledButton(onPressed: _busy ? null : _save, child: Text(tr(lang, 'احفظ', 'Save'))),
        ]);
      },
    );
  }
}

String transformationStatus(String s, String lang) => switch (s) {
      'pending_consent' => tr(lang, 'مستني موافقة العميل', 'Waiting for the client'),
      'published' => tr(lang, 'منشور', 'Public'),
      'declined' => tr(lang, 'العميل رفض', 'Declined'),
      'withdrawn' => tr(lang, 'العميل سحب موافقته', 'Withdrawn'),
      _ => s,
    };

class _TransformationsTab extends ConsumerWidget {
  const _TransformationsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(coachTransformationsProvider),
      onRetry: () => ref.invalidate(coachTransformationsProvider),
      builder: (items) => ListView(padding: const EdgeInsets.all(16), children: [
        Text(tr(lang, 'صور قبل وبعد لعملائك. مش بتتنشر غير لما العميل يوافق، وهو يختار اسمه يظهر ولا لأ.',
                "Before/after photos of your clients. They go public only when the client approves, and the client chooses whether their name shows."),
            style: const TextStyle(color: GM.muted)),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NewTransformationScreen())),
          icon: const Icon(Icons.add_photo_alternate_outlined),
          label: Text(tr(lang, 'تحوّل جديد', 'New transformation')),
        ),
        const SizedBox(height: 8),
        for (final t in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Panel(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Expanded(child: Text(t['title'] as String, style: const TextStyle(fontWeight: FontWeight.w800))),
                  Pill(transformationStatus(t['status'] as String, lang), fg: t['status'] == 'published' ? GM.good : t['status'] == 'pending_consent' ? GM.warn : GM.muted),
                  PopupMenuButton<String>(
                    onSelected: (_) async {
                      try {
                        await ref.read(apiProvider).post('/coach/transformations/${t['id']}/remove');
                        ref.invalidate(coachTransformationsProvider);
                      } catch (e) {
                        if (context.mounted) showError(context, ref, e);
                      }
                    },
                    itemBuilder: (_) => [PopupMenuItem(value: 'remove', child: Text(tr(lang, 'امسحه', 'Delete')))],
                  ),
                ]),
                Text(transformationFacts(t, lang), style: const TextStyle(color: GM.muted, fontSize: 12)),
                const SizedBox(height: 8),
                BeforeAfter(t: t, lang: lang),
              ]),
            ),
          ),
      ]),
    );
  }
}

class NewTransformationScreen extends ConsumerStatefulWidget {
  const NewTransformationScreen({super.key});
  @override
  ConsumerState<NewTransformationScreen> createState() => _NewTransformationScreenState();
}

class _NewTransformationScreenState extends ConsumerState<NewTransformationScreen> {
  final _title = TextEditingController();
  final _story = TextEditingController();
  final _weeks = TextEditingController();
  final _kg = TextEditingController();
  String? _clientId;
  XFile? _before, _after;
  List<int>? _beforeBytes, _afterBytes;
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_title, _story, _weeks, _kg]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pick(bool before) async {
    final f = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1400, imageQuality: 82);
    if (f == null) return;
    final bytes = await f.readAsBytes();
    setState(() {
      if (before) {
        _before = f;
        _beforeBytes = bytes;
      } else {
        _after = f;
        _afterBytes = bytes;
      }
    });
  }

  String _mime(XFile f) {
    final ext = f.name.split('.').last.toLowerCase();
    return f.mimeType ?? (ext == 'png' ? 'image/png' : ext == 'webp' ? 'image/webp' : 'image/jpeg');
  }

  Future<void> _send() async {
    final lang = ref.read(langProvider);
    if (_clientId == null || _before == null || _after == null || _title.text.trim().length < 2) {
      toast(context, tr(lang, 'اختار العميل والصورتين واكتب عنوان', 'Pick the client and both photos, and write a title'));
      return;
    }
    setState(() => _busy = true);
    try {
      final api = ref.read(apiProvider);
      final r = await api.post('/coach/transformations', {
        'clientId': _clientId,
        'title': _title.text.trim(),
        'story': _story.text.trim(),
        'weeks': int.tryParse(_weeks.text.trim()),
        'weightChangeKg': double.tryParse(_kg.text.trim().replaceAll(',', '.')),
        'beforeType': _mime(_before!),
        'beforeBytes': _beforeBytes!.length,
        'afterType': _mime(_after!),
        'afterBytes': _afterBytes!.length,
      }) as Map;
      await api.uploadTo(r['beforeUploadUrl'] as String, _beforeBytes!, _mime(_before!));
      await api.uploadTo(r['afterUploadUrl'] as String, _afterBytes!, _mime(_after!));
      await api.post('/coach/transformations/${r['id']}/submit');
      ref.invalidate(coachTransformationsProvider);
      if (!mounted) return;
      toast(context, tr(lang, 'اتبعت للعميل يوافق', 'Sent to the client to approve'));
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final clients = ref.watch(coachRosterProvider).value?.items ?? const [];
    Widget photo(bool before) {
      final bytes = before ? _beforeBytes : _afterBytes;
      return Expanded(
        child: InkWell(
          onTap: () => _pick(before),
          borderRadius: BorderRadius.circular(12),
          child: AspectRatio(
            aspectRatio: 3 / 4,
            child: Container(
              decoration: BoxDecoration(color: GM.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: GM.border)),
              clipBehavior: Clip.antiAlias,
              child: bytes != null
                  ? Image.memory(Uint8List.fromList(bytes), fit: BoxFit.cover)
                  : Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      const Icon(Icons.add_photo_alternate_outlined, color: GM.accent),
                      Text(before ? tr(lang, 'صورة قبل', 'Before photo') : tr(lang, 'صورة بعد', 'After photo')),
                    ]),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'تحوّل جديد', 'New transformation'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        DropdownButtonFormField<String>(
          initialValue: _clientId,
          decoration: InputDecoration(labelText: tr(lang, 'العميل', 'Client')),
          items: [for (final c in clients) DropdownMenuItem(value: c.clientUserId, child: Text(c.name))],
          onChanged: (v) => setState(() => _clientId = v),
        ),
        const SizedBox(height: 12),
        Row(children: [photo(true), const SizedBox(width: 8), photo(false)]),
        const SizedBox(height: 12),
        TextField(controller: _title, maxLength: 80, decoration: InputDecoration(labelText: tr(lang, 'العنوان', 'Title'), hintText: tr(lang, 'نزل 12 كيلو في 3 شهور', '-12 kg in 3 months'))),
        Row(children: [
          Expanded(child: TextField(controller: _weeks, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: tr(lang, 'عدد الأسابيع', 'Weeks')))),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: _kg,
              keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
              decoration: InputDecoration(labelText: tr(lang, 'فرق الوزن (كجم)', 'Weight change (kg)'), hintText: '-12'),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        TextField(controller: _story, maxLines: 3, maxLength: 600, decoration: InputDecoration(labelText: tr(lang, 'الحكاية باختصار', 'The story in short'))),
        const SizedBox(height: 8),
        Text(tr(lang, 'العميل هيوصله طلب موافقة. مش هيتنشر غير لما يوافق.', "The client gets an approval request. Nothing is public until they approve."),
            style: const TextStyle(color: GM.muted, fontSize: 12)),
        const SizedBox(height: 12),
        FilledButton(onPressed: _busy ? null : _send, child: Text(_busy ? tr(lang, 'بيترفع…', 'Uploading…') : tr(lang, 'ابعت للعميل يوافق', 'Send for approval'))),
      ]),
    );
  }
}

class _ReviewsTab extends ConsumerWidget {
  const _ReviewsTab();

  Future<void> _reply(BuildContext context, WidgetRef ref, Map<String, dynamic> r) async {
    final lang = ref.read(langProvider);
    final ctl = TextEditingController(text: r['coachReply'] as String? ?? '');
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'ردّك على التقييم', 'Your answer')),
        content: TextField(controller: ctl, autofocus: true, maxLines: 4, maxLength: 500, decoration: InputDecoration(hintText: tr(lang, 'بيظهر للكل تحت التقييم', 'Everyone sees it under the review'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'احفظ', 'Save'))),
        ],
      ),
    );
    ctl.dispose();
    if (text == null || !context.mounted) return;
    try {
      await ref.read(apiProvider).put('/coach/reviews/${r['id']}/reply', {'reply': text});
      ref.invalidate(coachReviewsProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(coachReviewsProvider),
      onRetry: () => ref.invalidate(coachReviewsProvider),
      builder: (d) {
        final items = [for (final x in d['items'] as List) x as Map<String, dynamic>];
        return ListView(padding: const EdgeInsets.all(16), children: [
          Row(children: [
            Text((d['ratingAvg'] as num).toStringAsFixed(1), style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w800)),
            const SizedBox(width: 10),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              starsRow(d['ratingAvg'] as num, size: 20),
              Text(tr(lang, '${d['ratingCount']} تقييم', '${d['ratingCount']} reviews'), style: const TextStyle(color: GM.muted)),
            ]),
          ]),
          const SizedBox(height: 6),
          Text(tr(lang, 'العملاء بيقدروا يقيّموك بعد أسبوعين تدريب، والتطبيق بيفكّرهم بعد شهر.', 'Clients can rate you after two weeks of training; the app reminds them after a month.'),
              style: const TextStyle(color: GM.muted, fontSize: 12)),
          const SizedBox(height: 12),
          if (items.isEmpty) Text(tr(lang, 'لسه مفيش تقييمات.', 'No reviews yet.'), style: const TextStyle(color: GM.muted)),
          for (final r in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Panel(
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    starsRow(r['rating'] as num),
                    const SizedBox(width: 8),
                    Expanded(child: Text(r['clientName'] as String, style: const TextStyle(fontWeight: FontWeight.w700))),
                    if (r['hidden'] == true) Pill(tr(lang, 'مخفي', 'Hidden'), fg: GM.muted),
                  ]),
                  if ((r['body'] as String).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(r['body'] as String)),
                  if (r['coachReply'] != null)
                    Padding(padding: const EdgeInsets.only(top: 6), child: Text(tr(lang, 'ردّك: ${r['coachReply']}', 'You: ${r['coachReply']}'), style: const TextStyle(color: GM.muted))),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(onPressed: () => _reply(context, ref, r), child: Text(r['coachReply'] == null ? tr(lang, 'ردّ', 'Reply') : tr(lang, 'عدّل الرد', 'Edit reply'))),
                  ),
                ]),
              ),
            ),
        ]);
      },
    );
  }
}

// ------------------------------------------------------------- member
/// Stars and a few words for the coach.
Future<void> rateCoach(BuildContext context, WidgetRef ref, String linkId, String coachName) async {
  final lang = ref.read(langProvider);
  Map<String, dynamic> d;
  try {
    d = await ref.read(myReviewProvider(linkId).future);
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return;
  }
  if (!context.mounted) return;
  if (d['canReview'] != true) {
    toast(context, tr(lang, 'تقدر تقيّم الكوتش بعد ${d['daysLeft']} يوم تدريب كمان', 'You can rate your coach after ${d['daysLeft']} more days of training'));
    return;
  }
  final old = d['review'] as Map<String, dynamic>?;
  var rating = old?['rating'] as int? ?? 0;
  final ctl = TextEditingController(text: old?['body'] as String? ?? '');
  final ok = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.viewInsetsOf(ctx).bottom + 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr(lang, 'قيّم $coachName', 'Rate $coachName'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 1; i <= 5; i++)
              IconButton(
                tooltip: '$i',
                onPressed: () => setLocal(() => rating = i),
                icon: Icon(i <= rating ? Icons.star_rounded : Icons.star_outline_rounded, size: 40, color: const Color(0xFFFFC53D)),
              ),
          ]),
          TextField(controller: ctl, maxLines: 4, maxLength: 1000, decoration: InputDecoration(hintText: tr(lang, 'إيه اللي عجبك؟ إيه اللي اتغيّر معاك؟', 'What did you like? What changed for you?'))),
          Text(tr(lang, 'التقييم بيظهر على صفحة الكوتش باسمك الأول بس.', "The review shows on the coach's page with your first name only."), style: const TextStyle(color: GM.faint, fontSize: 12)),
          const SizedBox(height: 12),
          FilledButton(onPressed: rating == 0 ? null : () => Navigator.pop(ctx, true), child: Text(tr(lang, 'ابعت التقييم', 'Send review'))),
        ]),
      ),
    ),
  );
  final body = ctl.text.trim();
  ctl.dispose();
  if (ok != true || !context.mounted) return;
  try {
    await ref.read(apiProvider).put('/me/coaches/$linkId/review', {'rating': rating, 'body': body});
    ref.invalidate(myReviewProvider(linkId));
    if (context.mounted) toast(context, tr(lang, 'شكراً على تقييمك 🙏', 'Thanks for your review 🙏'));
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
  }
}

/// Before/afters of me: approve, decline or take back.
class MyTransformationsSection extends ConsumerWidget {
  const MyTransformationsSection({super.key});

  Future<void> _answer(BuildContext context, WidgetRef ref, Map<String, dynamic> t, bool approve) async {
    final lang = ref.read(langProvider);
    var showName = false;
    if (approve) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setLocal) => AlertDialog(
            title: Text(tr(lang, 'توافق على النشر؟', 'Approve sharing?')),
            content: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(tr(lang, 'الصورتين هيظهروا على صفحة الكوتش. تقدر تسحب موافقتك في أي وقت.', "Both photos will show on the coach's page. You can take it back any time.")),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: showName,
                onChanged: (v) => setLocal(() => showName = v),
                title: Text(tr(lang, 'اظهر اسمي الأول', 'Show my first name')),
              ),
            ]),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(tr(lang, 'موافق', 'Approve'))),
            ],
          ),
        ),
      );
      if (ok != true) return;
    }
    try {
      await ref.read(apiProvider).post('/me/transformations/${t['id']}/consent', {'approve': approve, 'showName': showName});
      ref.invalidate(myTransformationsProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final items = ref.watch(myTransformationsProvider).value ?? const [];
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionTitle(tr(lang, 'صور التحوّل بتاعتك', 'Your transformation photos')),
      for (final t in items)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Panel(
            border: t['status'] == 'pending_consent' ? GM.accent : null,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(t['title'] as String, style: const TextStyle(fontWeight: FontWeight.w800)),
              Text(
                t['status'] == 'pending_consent'
                    ? tr(lang, '${t['coachName']} عايز ينشرها على صفحته', '${t['coachName']} wants to show this on their page')
                    : tr(lang, 'منشورة على صفحة ${t['coachName']}', "Public on ${t['coachName']}'s page"),
                style: const TextStyle(color: GM.muted, fontSize: 12),
              ),
              const SizedBox(height: 8),
              BeforeAfter(t: t, lang: lang),
              const SizedBox(height: 8),
              if (t['status'] == 'pending_consent')
                Row(children: [
                  Expanded(child: OutlinedButton(onPressed: () => _answer(context, ref, t, false), child: Text(tr(lang, 'لأ', 'No')))),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                      onPressed: () => _answer(context, ref, t, true),
                      child: Text(tr(lang, 'وافق', 'Approve')),
                    ),
                  ),
                ])
              else
                TextButton(
                  onPressed: () async {
                    try {
                      await ref.read(apiProvider).post('/me/transformations/${t['id']}/withdraw');
                      ref.invalidate(myTransformationsProvider);
                    } catch (e) {
                      if (context.mounted) showError(context, ref, e);
                    }
                  },
                  child: Text(tr(lang, 'اسحب موافقتي', 'Take back my approval')),
                ),
            ]),
          ),
        ),
    ]);
  }
}

/// Reviews and transformations on a coach's profile in the marketplace.
class CoachReputation extends ConsumerWidget {
  const CoachReputation({super.key, required this.coachId});
  final String coachId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final d = ref.watch(coachPublicBrandProvider(coachId)).value;
    if (d == null) return const SizedBox.shrink();
    final ts = [for (final x in d['transformations'] as List? ?? const []) x as Map<String, dynamic>];
    final reviews = [for (final x in d['reviews'] as List? ?? const []) x as Map<String, dynamic>];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (ts.isNotEmpty) ...[
        SectionTitle(tr(lang, 'تحوّلات العملاء', 'Client transformations')),
        SizedBox(
          height: 250,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (final t in ts)
              Container(
                width: 240,
                margin: const EdgeInsetsDirectional.only(end: 10),
                child: Panel(
                  padding: const EdgeInsets.all(10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(t['title'] as String, style: const TextStyle(fontWeight: FontWeight.w800), maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text(transformationFacts(t, lang), style: const TextStyle(color: GM.muted, fontSize: 12)),
                    const SizedBox(height: 6),
                    Expanded(child: BeforeAfter(t: t, lang: lang)),
                  ]),
                ),
              ),
          ]),
        ),
      ],
      if (reviews.isNotEmpty) ...[
        SectionTitle(tr(lang, 'آراء العملاء', 'Client reviews')),
        for (final r in reviews.take(10))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Panel(
              padding: const EdgeInsets.all(12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [starsRow(r['rating'] as num), const SizedBox(width: 8), Text(r['clientName'] as String, style: const TextStyle(fontWeight: FontWeight.w700))]),
                if ((r['body'] as String).isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(r['body'] as String)),
                if (r['coachReply'] != null)
                  Padding(padding: const EdgeInsets.only(top: 4), child: Text(tr(lang, 'ردّ الكوتش: ${r['coachReply']}', 'Coach: ${r['coachReply']}'), style: const TextStyle(color: GM.muted))),
              ]),
            ),
          ),
      ],
    ]);
  }
}
