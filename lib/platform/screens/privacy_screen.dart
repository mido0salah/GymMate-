import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../state.dart';
import '../ui.dart';

/// Download my data, and delete my account (required by Google Play and the App Store).
class PrivacyScreen extends ConsumerStatefulWidget {
  const PrivacyScreen({super.key});
  @override
  ConsumerState<PrivacyScreen> createState() => _PrivacyScreenState();
}

class _PrivacyScreenState extends ConsumerState<PrivacyScreen> {
  bool _busy = false;

  Future<void> _export() async {
    setState(() => _busy = true);
    try {
      final data = await ref.read(apiProvider).get('/me/export') as Map<String, dynamic>;
      if (mounted) setState(() => _busy = false);
      if (mounted) await Navigator.of(context).push(MaterialPageRoute(builder: (_) => MyDataScreen(data: data)));
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final lang = ref.read(langProvider);
    setState(() => _busy = true);
    try {
      final check = await ref.read(apiProvider).get('/me/deletion-check') as Map<String, dynamic>;
      if (!mounted) return;
      setState(() => _busy = false);
      if (check['canDelete'] != true) {
        await showDialog<void>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text(tr(lang, 'لسه مينفعش', 'Not yet')),
            content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final b in check['blockers'] as List) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('• ${lang == 'ar' ? b['ar'] : b['en']}')),
            ]),
            actions: [FilledButton(onPressed: () => Navigator.pop(c), child: Text(tr(lang, 'تمام', 'OK')))],
          ),
        );
        return;
      }
      final word = tr(lang, 'امسح', 'DELETE');
      final ctl = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => StatefulBuilder(
          builder: (c, set) => AlertDialog(
            title: Text(tr(lang, 'تمسح حسابك؟', 'Delete your account?')),
            content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr(
                lang,
                'هيتمسح ملفك وتمارينك وقياساتك وصورك وبوستاتك ورسايلك، ومش هينفع ترجعهم. الفواتير والمدفوعات بتفضل محفوظة من غير اسمك عشان القانون. الجيم بيفضل عنده سجل اشتراكك.',
                "Your profile, workouts, measurements, photos, posts and messages are deleted and can't be brought back. Receipts and payments are kept without your name, as the law requires. Your gym keeps its own record of your membership.",
              )),
              const SizedBox(height: 12),
              Text(tr(lang, 'اكتب "$word" للتأكيد', 'Type "$word" to confirm')),
              TextField(controller: ctl, autofocus: true, onChanged: (_) => set(() {})),
            ])),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr(lang, 'لا', 'Cancel'))),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Theme.of(c).colorScheme.error),
                onPressed: ctl.text.trim().toUpperCase() == word.toUpperCase() ? () => Navigator.pop(c, true) : null,
                child: Text(tr(lang, 'امسح نهائياً', 'Delete for good')),
              ),
            ],
          ),
        ),
      );
      if (ok != true) return;
      setState(() => _busy = true);
      await ref.read(apiProvider).post('/me/delete', {'confirm': 'DELETE'});
      if (!mounted) return;
      toast(context, tr(lang, 'حسابك اتمسح. مع السلامة 👋', 'Your account was deleted. Take care 👋'));
      Navigator.of(context).popUntil((r) => r.isFirst);
      await ref.read(sessionProvider.notifier).signOut();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'الخصوصية وبياناتي', 'Privacy and my data'))),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(tr(
          lang,
          'بياناتك بتاعتك. الكوتش أو الجيم بيشوفوا بس اللي إنت سمحت بيه، وتقدر توقف ده في أي وقت.',
          'Your data is yours. Coaches and gyms only see what you allow, and you can stop that any time.',
        )),
        const SizedBox(height: 16),
        Card(
          child: ListTile(
            leading: const Icon(Icons.download),
            title: Text(tr(lang, 'نزّل بياناتي', 'Download my data')),
            subtitle: Text(tr(lang, 'كل اللي عندنا عنك في ملف واحد', 'Everything we hold about you, in one file')),
            onTap: _busy ? null : _export,
          ),
        ),
        Card(
          child: ListTile(
            leading: Icon(Icons.delete_forever, color: Theme.of(context).colorScheme.error),
            title: Text(tr(lang, 'امسح حسابي', 'Delete my account'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
            onTap: _busy ? null : _delete,
          ),
        ),
        if (_busy) const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
      ]),
    );
  }
}

class MyDataScreen extends ConsumerWidget {
  const MyDataScreen({super.key, required this.data});
  final Map<String, dynamic> data;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final text = const JsonEncoder.withIndent('  ').convert(data);
    int count(Object? v) => v is List ? v.length : v is Map ? (v.values.whereType<List>().fold(0, (a, l) => a + l.length)) : (v == null ? 0 : 1);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'بياناتي', 'My data')), actions: [
        IconButton(
          tooltip: tr(lang, 'انسخ الكل', 'Copy all'),
          icon: const Icon(Icons.copy),
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: text));
            if (context.mounted) toast(context, tr(lang, 'اتنسخ. تقدر تلزقه في أي ملف.', 'Copied. Paste it into any file.'));
          },
        ),
      ]),
      body: ListView(children: [
        for (final e in data.entries.where((e) => e.key != 'exportedAt'))
          ExpansionTile(
            title: Text(e.key),
            trailing: Text('${count(e.value)}'),
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: SelectableText(const JsonEncoder.withIndent('  ').convert(e.value), style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
              ),
            ],
          ),
      ]),
    );
  }
}
