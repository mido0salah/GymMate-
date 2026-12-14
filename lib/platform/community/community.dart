import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../api/api_client.dart';
import '../state.dart';
import '../ui.dart';

// ------------------------------------------------------------------ models

class Post {
  Post(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  Map<String, dynamic> get author => json['author'] as Map<String, dynamic>;
  String get authorId => author['id'] as String;
  String get authorName => author['name'] as String;
  bool get authorIsCoach => author['isCoach'] as bool? ?? false;
  String? get gymName => json['gymName'] as String?;
  String get kind => json['kind'] as String;
  String get body => json['body'] as String;
  Map<String, dynamic>? get attachment => json['attachment'] as Map<String, dynamic>?;
  int get likeCount => json['likeCount'] as int;
  int get commentCount => json['commentCount'] as int;
  bool get likedByMe => json['likedByMe'] as bool;
  bool get mine => json['mine'] as bool;
  String get status => json['status'] as String;
  DateTime get createdAt => DateTime.parse(json['createdAt'] as String).toLocal();
}

class PostComment {
  PostComment(this.json);
  final Map<String, dynamic> json;
  String get id => json['id'] as String;
  String get authorId => (json['author'] as Map)['id'] as String;
  String get authorName => (json['author'] as Map)['name'] as String;
  bool get authorIsCoach => (json['author'] as Map)['isCoach'] as bool? ?? false;
  String get body => json['body'] as String;
  bool get mine => json['mine'] as bool;
  DateTime get createdAt => DateTime.parse(json['createdAt'] as String).toLocal();
}

typedef CommunityStatus = ({bool open, List<({String id, String name})> gyms});
typedef FeedQuery = ({String scope, String? gymId, String? userId});

final communityStatusProvider = FutureProvider<CommunityStatus>((ref) async {
  final r = await ref.watch(apiProvider).get('/community/status') as Map;
  return (open: r['open'] as bool, gyms: [for (final g in r['gyms'] as List) (id: g['id'] as String, name: g['name'] as String)]);
});

/// First page of a feed; older posts load from [FeedList].
final feedProvider = FutureProvider.family<(List<Post>, String?), FeedQuery>((ref, q) async {
  final r = await ref.watch(apiProvider).get('/community/feed', query: {'scope': q.scope, 'gymId': q.gymId, 'userId': q.userId, 'limit': 20}) as Map;
  return ([for (final p in r['items'] as List) Post(p as Map<String, dynamic>)], r['nextCursor'] as String?);
});

final commentsProvider = FutureProvider.family<List<PostComment>, String>((ref, postId) async {
  final r = await ref.watch(apiProvider).get('/community/posts/$postId/comments') as Map;
  return [for (final c in r['items'] as List) PostComment(c as Map<String, dynamic>)];
});

final communityProfileProvider = FutureProvider.family<Map<String, dynamic>, String>((ref, userId) async {
  return await ref.watch(apiProvider).get('/community/users/$userId') as Map<String, dynamic>;
});

String timeAgo(DateTime t, String lang) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return tr(lang, 'دلوقتي', 'now');
  if (d.inHours < 1) return tr(lang, 'من ${d.inMinutes} د', '${d.inMinutes}m');
  if (d.inDays < 1) return tr(lang, 'من ${d.inHours} س', '${d.inHours}h');
  if (d.inDays < 7) return tr(lang, 'من ${d.inDays} يوم', '${d.inDays}d');
  return DateFormat.MMMd(lang).format(t);
}

const reportReasons = {
  'spam': ('سبام', 'Spam'),
  'harassment': ('تنمّر أو إساءة', 'Harassment'),
  'nudity': ('محتوى غير لائق', 'Inappropriate content'),
  'hate': ('كراهية', 'Hate'),
  'dangerous_advice': ('نصيحة خطيرة (منشطات، أدوية...)', 'Dangerous advice (steroids, drugs...)'),
  'selling': ('بيع برّه التطبيق', 'Selling outside the app'),
  'other': ('حاجة تانية', 'Something else'),
};

/// Asks for a reason and files the report. Returns true when it was sent.
Future<bool> reportContent(BuildContext context, WidgetRef ref, String type, String id) async {
  final lang = ref.read(langProvider);
  final reason = await showModalBottomSheet<String>(
    context: context,
    builder: (c) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        ListTile(title: Text(tr(lang, 'إيه المشكلة؟', "What's wrong?"), style: Theme.of(c).textTheme.titleMedium)),
        for (final e in reportReasons.entries) ListTile(title: Text(tr(lang, e.value.$1, e.value.$2)), onTap: () => Navigator.pop(c, e.key)),
      ]),
    ),
  );
  if (reason == null) return false;
  try {
    await ref.read(apiProvider).post('/community/reports', {'targetType': type, 'targetId': id, 'reason': reason});
    if (context.mounted) toast(context, tr(lang, 'شكراً، هنراجعه', "Thanks, we'll review it"));
    return true;
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return false;
  }
}

Future<void> blockUser(BuildContext context, WidgetRef ref, String userId, String name) async {
  final lang = ref.read(langProvider);
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(tr(lang, 'تحظر $name؟', 'Block $name?')),
      content: Text(tr(lang, 'مش هتشوفوا بوستات ولا تعليقات بعض، وهتتلغي المتابعة بينكم.', "You won't see each other's posts or comments, and you'll stop following each other.")),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(tr(lang, 'لا', 'Cancel'))),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(tr(lang, 'احظر', 'Block'))),
      ],
    ),
  );
  if (ok != true) return;
  try {
    await ref.read(apiProvider).post('/community/users/$userId/block');
    ref.invalidate(feedProvider);
    ref.invalidate(communityProfileProvider(userId));
    if (context.mounted) toast(context, tr(lang, 'اتحظر', 'Blocked'));
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
  }
}

// ------------------------------------------------------------------ screens

class CommunityScreen extends ConsumerWidget {
  const CommunityScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(communityStatusProvider),
      onRetry: () => ref.invalidate(communityStatusProvider),
      builder: (s) {
        if (!s.open) {
          return Scaffold(
            appBar: AppBar(title: Text(tr(lang, 'المجتمع', 'Community'))),
            body: Center(child: Padding(padding: const EdgeInsets.all(32), child: Text(tr(lang, 'المجتمع لسه مفتحش. قريب!', "The community isn't open yet. Soon!"), textAlign: TextAlign.center))),
          );
        }
        final tabs = <(String, FeedQuery)>[
          (tr(lang, 'الكل', 'Everyone'), (scope: 'all', gymId: null, userId: null)),
          (tr(lang, 'بتابعهم', 'Following'), (scope: 'following', gymId: null, userId: null)),
          for (final g in s.gyms) (g.name, (scope: 'gym', gymId: g.id, userId: null)),
        ];
        return DefaultTabController(
          length: tabs.length,
          child: Scaffold(
            appBar: AppBar(
              title: Text(tr(lang, 'المجتمع', 'Community')),
              bottom: TabBar(isScrollable: tabs.length > 3, tabs: [for (final t in tabs) Tab(text: t.$1)]),
            ),
            floatingActionButton: FloatingActionButton.extended(
              heroTag: null,
              icon: const Icon(Icons.edit),
              label: Text(tr(lang, 'بوست جديد', 'New post')),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ComposePostScreen())),
            ),
            body: TabBarView(children: [for (final t in tabs) FeedList(query: t.$2)]),
          ),
        );
      },
    );
  }
}

class FeedList extends ConsumerStatefulWidget {
  const FeedList({super.key, required this.query, this.header});
  final FeedQuery query;
  final Widget? header;
  @override
  ConsumerState<FeedList> createState() => _FeedListState();
}

class _FeedListState extends ConsumerState<FeedList> {
  final _more = <Post>[];
  String? _cursor;
  bool _loadingMore = false, _usedFirstCursor = false;

  Future<void> _loadMore(String? cursor) async {
    if (_loadingMore || cursor == null) return;
    setState(() => _loadingMore = true);
    try {
      final q = widget.query;
      final r = await ref.read(apiProvider).get('/community/feed', query: {'scope': q.scope, 'gymId': q.gymId, 'userId': q.userId, 'limit': 20, 'cursor': cursor}) as Map;
      setState(() {
        _more.addAll([for (final p in r['items'] as List) Post(p as Map<String, dynamic>)]);
        _cursor = r['nextCursor'] as String?;
        _usedFirstCursor = true;
      });
    } catch (_) {
      // Pull to refresh tries again.
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return AsyncView(
      ref.watch(feedProvider(widget.query)),
      onRetry: () => ref.invalidate(feedProvider(widget.query)),
      builder: (first) {
        final posts = [...first.$1, ..._more];
        final next = _usedFirstCursor ? _cursor : first.$2;
        return RefreshIndicator(
          onRefresh: () async {
            setState(() {
              _more.clear();
              _cursor = null;
              _usedFirstCursor = false;
            });
            ref.invalidate(feedProvider(widget.query));
            await ref.read(feedProvider(widget.query).future);
          },
          child: ListView.builder(
            padding: const EdgeInsets.only(bottom: 96),
            itemCount: posts.length + 2,
            itemBuilder: (_, i) {
              if (i == 0) return widget.header ?? const SizedBox.shrink();
              if (i == posts.length + 1) {
                if (posts.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(40),
                    child: Text(
                      widget.query.scope == 'following'
                          ? tr(lang, 'تابع ناس من "الكل" عشان تشوف بوستاتهم هنا', 'Follow people from "Everyone" to see their posts here')
                          : tr(lang, 'مفيش بوستات لسه. ابدأ إنت!', 'No posts yet. Be the first!'),
                      textAlign: TextAlign.center,
                    ),
                  );
                }
                if (next == null) return const SizedBox.shrink();
                _loadMore(next);
                return const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
              }
              return PostCard(post: posts[i - 1], onChanged: () => ref.invalidate(feedProvider(widget.query)));
            },
          ),
        );
      },
    );
  }
}

class PostCard extends ConsumerStatefulWidget {
  const PostCard({super.key, required this.post, this.onChanged, this.openComments = true});
  final Post post;
  final VoidCallback? onChanged;
  final bool openComments;
  @override
  ConsumerState<PostCard> createState() => _PostCardState();
}

class _PostCardState extends ConsumerState<PostCard> {
  late Post _post = widget.post;
  bool _busy = false;

  @override
  void didUpdateWidget(PostCard old) {
    super.didUpdateWidget(old);
    if (old.post.json != widget.post.json) _post = widget.post;
  }

  Future<void> _like() async {
    if (_busy) return;
    final liked = _post.likedByMe;
    // Show the change at once; the server's answer replaces it.
    setState(() {
      _busy = true;
      _post = Post({..._post.json, 'likedByMe': !liked, 'likeCount': _post.likeCount + (liked ? -1 : 1)});
    });
    try {
      final api = ref.read(apiProvider);
      final path = '/community/posts/${_post.id}/like';
      final r = (liked ? await api.delete(path) : await api.post(path)) as Map<String, dynamic>;
      if (mounted) setState(() => _post = Post(r));
    } catch (e) {
      if (mounted) {
        setState(() => _post = widget.post);
        showError(context, ref, e);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _menu(String action) async {
    final lang = ref.read(langProvider);
    switch (action) {
      case 'delete':
        try {
          await ref.read(apiProvider).delete('/community/posts/${_post.id}');
          ref.invalidate(feedProvider);
          widget.onChanged?.call();
          if (mounted) toast(context, tr(lang, 'اتمسح', 'Deleted'));
          if (mounted && !widget.openComments) Navigator.of(context).pop();
        } catch (e) {
          if (mounted) showError(context, ref, e);
        }
      case 'report':
        await reportContent(context, ref, 'post', _post.id);
      case 'block':
        await blockUser(context, ref, _post.authorId, _post.authorName);
        widget.onChanged?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final p = _post;
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: InkWell(
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CommunityProfileScreen(userId: p.authorId))),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(children: [
                    CircleAvatar(radius: 18, child: Text(p.authorName.isEmpty ? '?' : p.authorName.characters.first)),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Flexible(child: Text(p.authorName, style: theme.textTheme.titleSmall, overflow: TextOverflow.ellipsis)),
                          if (p.authorIsCoach) ...[const SizedBox(width: 4), Icon(Icons.verified, size: 16, color: theme.colorScheme.primary)],
                        ]),
                        Text([timeAgo(p.createdAt, lang), if (p.gymName != null) '🔒 ${p.gymName}'].join(' · '), style: theme.textTheme.bodySmall),
                      ]),
                    ),
                  ]),
                ),
              ),
            ),
            PopupMenuButton<String>(
              onSelected: _menu,
              itemBuilder: (_) => [
                if (p.mine) PopupMenuItem(value: 'delete', child: Text(tr(lang, 'امسح', 'Delete'))),
                if (!p.mine) PopupMenuItem(value: 'report', child: Text(tr(lang, 'إبلاغ', 'Report'))),
                if (!p.mine) PopupMenuItem(value: 'block', child: Text(tr(lang, 'حظر ${p.authorName}', 'Block ${p.authorName}'))),
              ],
            ),
          ]),
          if (p.status == 'hidden')
            Padding(
              padding: const EdgeInsets.only(bottom: 6, right: 8),
              child: Text(tr(lang, 'البوست ده مستخبي لحد ما نراجعه بسبب بلاغات.', 'This post is hidden while we review reports.'), style: TextStyle(color: theme.colorScheme.error)),
            ),
          if (p.body.isNotEmpty) Padding(padding: const EdgeInsets.only(right: 8, bottom: 6), child: Text(p.body, style: theme.textTheme.bodyLarge)),
          if (p.attachment != null) Padding(padding: const EdgeInsets.only(right: 8, bottom: 6), child: AttachmentCard(kind: p.kind, data: p.attachment!)),
          Row(children: [
            TextButton.icon(
              onPressed: _like,
              icon: Icon(p.likedByMe ? Icons.favorite : Icons.favorite_border, color: p.likedByMe ? Colors.red : null),
              label: Text('${p.likeCount}'),
            ),
            TextButton.icon(
              onPressed: widget.openComments ? () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PostScreen(post: p))).then((_) => widget.onChanged?.call()) : null,
              icon: const Icon(Icons.mode_comment_outlined),
              label: Text('${p.commentCount}'),
            ),
          ]),
        ]),
      ),
    );
  }
}

class AttachmentCard extends ConsumerWidget {
  const AttachmentCard({super.key, required this.kind, required this.data});
  final String kind;
  final Map<String, dynamic> data;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    num? n(String k) => data[k] as num?;
    final lines = <String>[
      if (kind == 'record' && n('weightKg') != null) '${fmtKg(n('weightKg')!.toDouble())} ${tr(lang, 'كجم', 'kg')}${n('reps') != null ? ' × ${n('reps')}' : ''}',
      if (n('durationMin') != null) tr(lang, '${n('durationMin')} دقيقة', '${n('durationMin')} min'),
      if (n('exercises') != null) tr(lang, '${n('exercises')} تمارين', '${n('exercises')} exercises'),
      if (n('sets') != null) tr(lang, '${n('sets')} مجموعة', '${n('sets')} sets'),
      if (n('volumeKg') != null) tr(lang, 'حجم ${fmtKg(n('volumeKg')!.toDouble())} كجم', '${fmtKg(n('volumeKg')!.toDouble())} kg volume'),
      if (data['change'] != null) data['change'] as String,
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: theme.colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        Text(switch (kind) { 'record' => '🏆', 'progress' => '📈', _ => '🏋️' }, style: const TextStyle(fontSize: 28)),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(data['title'] as String? ?? '', style: theme.textTheme.titleMedium),
            if (lines.isNotEmpty) Text(lines.join(' · ')),
          ]),
        ),
      ]),
    );
  }
}

class PostScreen extends ConsumerStatefulWidget {
  const PostScreen({super.key, required this.post});
  final Post post;
  @override
  ConsumerState<PostScreen> createState() => _PostScreenState();
}

class _PostScreenState extends ConsumerState<PostScreen> {
  final _text = TextEditingController();
  late Post _post = widget.post;
  bool _sending = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final r = await ref.read(apiProvider).get('/community/posts/${_post.id}') as Map<String, dynamic>;
    if (mounted) setState(() => _post = Post(r));
  }

  Future<void> _send() async {
    final body = _text.text.trim();
    if (body.isEmpty) return;
    setState(() => _sending = true);
    try {
      await ref.read(apiProvider).post('/community/posts/${_post.id}/comments', {'body': body});
      _text.clear();
      ref.invalidate(commentsProvider(_post.id));
      await _reload();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _commentMenu(PostComment c, String action) async {
    if (action == 'report') {
      await reportContent(context, ref, 'comment', c.id);
      return;
    }
    try {
      await ref.read(apiProvider).delete('/community/comments/${c.id}');
      ref.invalidate(commentsProvider(_post.id));
      await _reload();
    } catch (e) {
      if (mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'البوست', 'Post'))),
      body: Column(children: [
        Expanded(
          child: RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(commentsProvider(_post.id));
              await _reload();
            },
            child: ListView(children: [
              PostCard(key: ValueKey(_post.json), post: _post, openComments: false),
              const SizedBox(height: 8),
              AsyncView(
                ref.watch(commentsProvider(_post.id)),
                onRetry: () => ref.invalidate(commentsProvider(_post.id)),
                builder: (items) => Column(children: [
                  if (items.isEmpty) Padding(padding: const EdgeInsets.all(24), child: Text(tr(lang, 'مفيش تعليقات لسه', 'No comments yet'))),
                  for (final c in items)
                    ListTile(
                      leading: CircleAvatar(radius: 16, child: Text(c.authorName.isEmpty ? '?' : c.authorName.characters.first)),
                      title: Row(children: [
                        Flexible(child: Text(c.authorName, style: theme.textTheme.titleSmall)),
                        if (c.authorIsCoach) ...[const SizedBox(width: 4), Icon(Icons.verified, size: 14, color: theme.colorScheme.primary)],
                        const SizedBox(width: 6),
                        Text(timeAgo(c.createdAt, lang), style: theme.textTheme.bodySmall),
                      ]),
                      subtitle: Text(c.body, style: theme.textTheme.bodyMedium),
                      trailing: PopupMenuButton<String>(
                        onSelected: (a) => _commentMenu(c, a),
                        itemBuilder: (_) => [
                          if (c.mine || _post.mine) PopupMenuItem(value: 'delete', child: Text(tr(lang, 'امسح', 'Delete'))),
                          if (!c.mine) PopupMenuItem(value: 'report', child: Text(tr(lang, 'إبلاغ', 'Report'))),
                        ],
                      ),
                    ),
                ]),
              ),
            ]),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: _text,
                  maxLength: 500,
                  minLines: 1,
                  maxLines: 4,
                  decoration: InputDecoration(hintText: tr(lang, 'اكتب تعليق...', 'Write a comment...'), counterText: ''),
                ),
              ),
              IconButton(tooltip: tr(lang, 'ابعت', 'Send'), onPressed: _sending ? null : _send, icon: const Icon(Icons.send)),
            ]),
          ),
        ),
      ]),
    );
  }
}

class ComposePostScreen extends ConsumerStatefulWidget {
  const ComposePostScreen({super.key, this.kind = 'text', this.attachment, this.initialText = ''});
  final String kind;
  final Map<String, dynamic>? attachment;
  final String initialText;
  @override
  ConsumerState<ComposePostScreen> createState() => _ComposePostScreenState();
}

class _ComposePostScreenState extends ConsumerState<ComposePostScreen> {
  late final _text = TextEditingController(text: widget.initialText);
  String? _gymId;
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _post() async {
    final lang = ref.read(langProvider);
    if (_text.text.trim().isEmpty && widget.attachment == null) return;
    setState(() => _busy = true);
    try {
      await ref.read(apiProvider).post('/community/posts', {
        'kind': widget.kind,
        'body': _text.text.trim(),
        if (widget.attachment != null) 'attachment': widget.attachment,
        'gymId': _gymId,
      });
      ref.invalidate(feedProvider);
      if (mounted) {
        toast(context, tr(lang, 'اتنشر', 'Posted'));
        Navigator.of(context).pop(true);
      }
    } on ApiException catch (e) {
      if (mounted) {
        if (e.code == 'links_not_allowed') {
          toast(context, tr(lang, 'اللينكات مش مسموحة في البوستات', "Links aren't allowed in posts"));
        } else {
          showError(context, ref, e);
        }
      }
    } catch (e) {
      if (mounted) showError(context, ref, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    final gyms = ref.watch(communityStatusProvider).value?.gyms ?? const [];
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'بوست جديد', 'New post')), actions: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: FilledButton(onPressed: _busy ? null : _post, child: Text(tr(lang, 'انشر', 'Post'))),
        ),
      ]),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        if (widget.attachment != null) ...[AttachmentCard(kind: widget.kind, data: widget.attachment!), const SizedBox(height: 12)],
        TextField(
          controller: _text,
          autofocus: widget.attachment == null,
          maxLength: 2000,
          minLines: 4,
          maxLines: 12,
          decoration: InputDecoration(hintText: tr(lang, 'شارك تمرينك، سؤال، أو نصيحة...', 'Share a workout, a question or a tip...'), border: const OutlineInputBorder()),
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<String?>(
          initialValue: _gymId,
          isExpanded: true,
          decoration: InputDecoration(labelText: tr(lang, 'مين يشوفه', 'Who can see it')),
          items: [
            DropdownMenuItem(value: null, child: Text(tr(lang, 'الكل', 'Everyone'))),
            for (final g in gyms) DropdownMenuItem(value: g.id, child: Text(tr(lang, 'أعضاء ${g.name} بس', '${g.name} members only'))),
          ],
          onChanged: (v) => setState(() => _gymId = v),
        ),
        const SizedBox(height: 16),
        Text(
          tr(lang, 'خلّيك محترم. ممنوع بيع أو ترويج منشطات أو أدوية، وممنوع اللينكات.', 'Be kind. No selling, no steroids or drugs, and no links.'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ]),
    );
  }
}

class CommunityProfileScreen extends ConsumerWidget {
  const CommunityProfileScreen({super.key, required this.userId});
  final String userId;

  Future<void> _follow(BuildContext context, WidgetRef ref, bool on) async {
    try {
      final api = ref.read(apiProvider);
      final path = '/community/users/$userId/follow';
      on ? await api.post(path) : await api.delete(path);
      ref.invalidate(communityProfileProvider(userId));
      ref.invalidate(feedProvider);
    } catch (e) {
      if (context.mounted) showError(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(tr(lang, 'الملف', 'Profile'))),
      body: AsyncView(
        ref.watch(communityProfileProvider(userId)),
        onRetry: () => ref.invalidate(communityProfileProvider(userId)),
        builder: (p) {
          final name = p['name'] as String;
          final header = Padding(
            padding: const EdgeInsets.all(16),
            child: Column(children: [
              CircleAvatar(radius: 36, child: Text(name.isEmpty ? '?' : name.characters.first, style: theme.textTheme.headlineSmall)),
              const SizedBox(height: 8),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Text(name, style: theme.textTheme.titleLarge),
                if (p['isCoach'] == true) ...[const SizedBox(width: 6), Icon(Icons.verified, color: theme.colorScheme.primary)],
              ]),
              const SizedBox(height: 12),
              Row(children: [
                StatTile(tr(lang, 'بوستات', 'Posts'), '${p['posts']}'),
                StatTile(tr(lang, 'متابعين', 'Followers'), '${p['followers']}'),
                StatTile(tr(lang, 'بيتابع', 'Following'), '${p['following']}'),
              ]),
              const SizedBox(height: 12),
              if (p['me'] != true)
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  if (p['blockedByMe'] == true)
                    OutlinedButton(
                      onPressed: () async {
                        await ref.read(apiProvider).delete('/community/users/$userId/block');
                        ref.invalidate(communityProfileProvider(userId));
                        ref.invalidate(feedProvider);
                      },
                      child: Text(tr(lang, 'إلغاء الحظر', 'Unblock')),
                    )
                  else ...[
                    p['followedByMe'] == true
                        ? OutlinedButton(onPressed: () => _follow(context, ref, false), child: Text(tr(lang, 'إلغاء المتابعة', 'Unfollow')))
                        : FilledButton(onPressed: () => _follow(context, ref, true), child: Text(tr(lang, 'تابع', 'Follow'))),
                    const SizedBox(width: 8),
                    PopupMenuButton<String>(
                      onSelected: (a) async {
                        if (a == 'report') await reportContent(context, ref, 'user', userId);
                        if (a == 'block' && context.mounted) await blockUser(context, ref, userId, name);
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 'report', child: Text(tr(lang, 'إبلاغ', 'Report'))),
                        PopupMenuItem(value: 'block', child: Text(tr(lang, 'حظر', 'Block'))),
                      ],
                    ),
                  ],
                ]),
            ]),
          );
          if (p['blockedByMe'] == true) return ListView(children: [header]);
          return FeedList(query: (scope: 'user', gymId: null, userId: userId), header: header);
        },
      ),
    );
  }
}

/// Small entry point used on the Train tab.
class CommunityButton extends ConsumerWidget {
  const CommunityButton({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    return IconButton(
      tooltip: tr(lang, 'المجتمع', 'Community'),
      icon: const Icon(Icons.groups_outlined),
      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CommunityScreen())),
    );
  }
}
