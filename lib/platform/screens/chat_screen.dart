import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../api/models.dart';
import '../state.dart';
import '../ui.dart';
import 'chat_media.dart';

/// One conversation. New messages arrive live; sending is safe to retry.
class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key, required this.conversationId, required this.title});
  final String conversationId;
  final String title;
  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _Pending {
  _Pending(this.clientId, this.body, [this.media]);
  final String clientId;
  final String body;
  final OutgoingMedia? media;
  bool failed = false;
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _input = TextEditingController();
  final List<ChatMessage> _messages = []; // newest first
  final List<_Pending> _pending = [];
  String? _cursor;
  bool _loading = true, _canWrite = true, _recording = false;
  Object? _error;
  StreamSubscription<(String, Map<String, dynamic>)>? _live;

  String get _base => '/conversations/${widget.conversationId}';

  @override
  void initState() {
    super.initState();
    _load();
    _live = ref.read(liveEventsProvider)?.stream.listen((e) {
      if (e.$1 == 'message.created' && e.$2['conversationId'] == widget.conversationId) _refreshNewest();
    });
    final conv = (ref.read(conversationsProvider).value ?? const []).where((c) => c.id == widget.conversationId).firstOrNull;
    _canWrite = conv?.canWrite ?? true;
  }

  @override
  void dispose() {
    _live?.cancel();
    _input.dispose();
    super.dispose();
  }

  Future<void> _load({bool older = false}) async {
    try {
      final r = await ref.read(apiProvider).get('$_base/messages', query: {'limit': 40, 'cursor': older ? _cursor : null}) as Map;
      final items = [for (final m in r['items'] as List) ChatMessage(m as Map<String, dynamic>)];
      setState(() {
        if (!older) _messages.clear();
        _messages.addAll(items);
        _cursor = r['nextCursor'] as String?;
        _loading = false;
        _error = null;
      });
      _markRead();
    } catch (e) {
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  Future<void> _refreshNewest() async {
    try {
      final r = await ref.read(apiProvider).get('$_base/messages', query: {'limit': 20}) as Map;
      final known = _messages.map((m) => m.id).toSet();
      final fresh = [for (final m in r['items'] as List) ChatMessage(m as Map<String, dynamic>)].where((m) => !known.contains(m.id)).toList();
      if (fresh.isEmpty || !mounted) return;
      setState(() {
        _messages.insertAll(0, fresh);
        _messages.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        _pending.removeWhere((p) => fresh.any((m) => m.clientId == p.clientId));
      });
      _markRead();
    } catch (_) {}
  }

  Future<void> _markRead() async {
    try {
      await ref.read(apiProvider).post('$_base/read');
      ref.invalidate(conversationsProvider);
    } catch (_) {}
  }

  Future<void> _sendMedia(OutgoingMedia m) async {
    final p = _Pending(newId(), m.caption, m);
    setState(() {
      _recording = false;
      _pending.add(p);
    });
    await _send(p, true);
  }

  Future<void> _attach() async {
    final m = await pickMedia(context, ref);
    if (m != null && mounted) await _sendMedia(m);
  }

  Future<void> _send([_Pending? retry, bool fresh = false]) async {
    final p = retry ?? _Pending(newId(), _input.text.trim());
    if (p.body.isEmpty && p.media == null) return;
    if (retry == null) {
      _input.clear();
      setState(() => _pending.add(p));
    } else if (!fresh) {
      setState(() => p.failed = false);
    }
    try {
      final media = p.media;
      final m = ChatMessage(
        media != null
            ? await sendMedia(ref, widget.conversationId, p.clientId, media)
            : await ref.read(apiProvider).post('$_base/messages', {'clientId': p.clientId, 'body': p.body}) as Map<String, dynamic>,
      );
      if (!mounted) return;
      setState(() {
        _pending.remove(p);
        if (!_messages.any((x) => x.id == m.id)) _messages.insert(0, m);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => p.failed = true);
      showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final me = ref.watch(meProvider).value?.id;
    final scheme = Theme.of(context).colorScheme;
    final time = DateFormat.Hm(lang);
    final day = DateFormat.MMMd(lang);

    Widget bubble({required String text, required bool mine, String? meta, bool failed = false, VoidCallback? onRetry, Widget? media}) => Align(
      alignment: mine ? AlignmentDirectional.centerEnd : AlignmentDirectional.centerStart,
      child: GestureDetector(
        onTap: onRetry,
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
          margin: const EdgeInsets.symmetric(vertical: 3),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: mine ? scheme.primaryContainer : scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(14)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              ?media,
              if (media != null && text.isNotEmpty) const SizedBox(height: 6),
              if (text.isNotEmpty) Text(text),
              const SizedBox(height: 2),
              Text(
                failed ? tr(lang, 'ما اتبعتتش · دوس عشان تعيد', 'Not sent · tap to retry') : (meta ?? '⏳'),
                style: TextStyle(fontSize: 10, color: failed ? scheme.error : scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );

    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Column(
        children: [
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(child: Text(errorText(_error!, lang)))
                : ListView(
                    reverse: true,
                    padding: const EdgeInsets.all(12),
                    children: [
                      for (final p in _pending.reversed)
                        bubble(
                          text: p.body,
                          mine: true,
                          failed: p.failed,
                          onRetry: p.failed ? () => _send(p) : null,
                          media: p.media == null
                              ? null
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      p.media!.kind == 'voice'
                                          ? Icons.mic
                                          : p.media!.kind == 'image'
                                          ? Icons.photo
                                          : Icons.videocam,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(p.failed ? tr(lang, 'ما اتبعتش', 'Not sent') : tr(lang, 'بيترفع…', 'Uploading…')),
                                  ],
                                ),
                        ),
                      for (final m in _messages)
                        bubble(
                          text: m.body,
                          mine: m.senderId == me,
                          media: m.attachmentKind == null ? null : AttachmentView(kind: m.attachmentKind!, url: m.attachmentUrl, durationS: m.durationS),
                          meta: DateUtils.isSameDay(m.createdAt, DateTime.now())
                              ? time.format(m.createdAt)
                              : '${day.format(m.createdAt)} ${time.format(m.createdAt)}',
                        ),
                      if (_cursor != null)
                        Center(
                          child: TextButton(onPressed: () => _load(older: true), child: Text(tr(lang, 'رسايل أقدم', 'Older messages'))),
                        ),
                      if (_messages.isEmpty && _pending.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(24),
                          child: Center(child: Text(tr(lang, 'ابدأ الكلام 👋', 'Say hello 👋'))),
                        ),
                    ],
                  ),
          ),
          SafeArea(
            top: false,
            child: _canWrite
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(4, 4, 8, 8),
                    child: _recording
                        ? VoiceRecorderBar(onDone: _sendMedia, onCancel: () => mounted ? setState(() => _recording = false) : null)
                        : Row(
                            children: [
                              IconButton(tooltip: tr(lang, 'صورة أو فيديو', 'Photo or video'), onPressed: _attach, icon: const Icon(Icons.attach_file)),
                              Expanded(
                                child: TextField(
                                  controller: _input,
                                  minLines: 1,
                                  maxLines: 4,
                                  textInputAction: TextInputAction.send,
                                  onSubmitted: (_) => _send(),
                                  decoration: InputDecoration(hintText: tr(lang, 'اكتب رسالة…', 'Type a message…'), border: const OutlineInputBorder()),
                                ),
                              ),
                              const SizedBox(width: 4),
                              ValueListenableBuilder(
                                valueListenable: _input,
                                builder: (_, v, _) => v.text.trim().isEmpty
                                    ? IconButton.filled(
                                        tooltip: tr(lang, 'فويس نوت', 'Voice note'),
                                        onPressed: () => setState(() => _recording = true),
                                        icon: const Icon(Icons.mic),
                                      )
                                    : IconButton.filled(onPressed: () => _send(), icon: const Icon(Icons.send)),
                              ),
                            ],
                          ),
                  )
                : Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(tr(lang, 'المحادثة دي اتقفلت لأن التدريب خلص.', 'This chat is closed because the coaching ended.')),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Opens the chat for a coach–client link.
Future<void> openChatForLink(BuildContext context, WidgetRef ref, String linkId, String title) async {
  ref.invalidate(conversationsProvider);
  final list = await ref.read(conversationsProvider.future);
  final c = list.where((c) => c.coachClientId == linkId).firstOrNull;
  if (!context.mounted) return;
  if (c == null) {
    toast(context, tr(ref.read(langProvider), 'المحادثة بتفتح لما التدريب يبدأ', 'The chat opens once coaching starts'));
    return;
  }
  await Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => ChatScreen(conversationId: c.id, title: title),
    ),
  );
}
