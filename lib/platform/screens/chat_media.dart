import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:url_launcher/url_launcher.dart';

import '../state.dart';
import '../theme.dart';
import '../ui.dart';

// Voice notes, photos and form videos in the coach chat: recording, picking,
// uploading and showing them in a bubble.

String mmss(int s) => '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';

String _mimeFor(String name, String fallback) {
  final ext = name.split('.').last.toLowerCase();
  return switch (ext) {
    'm4a' || 'aac' => 'audio/mp4',
    'mp3' => 'audio/mpeg',
    'wav' => 'audio/wav',
    'ogg' => 'audio/ogg',
    'webm' => fallback.startsWith('audio') ? 'audio/webm' : 'video/webm',
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'webp' => 'image/webp',
    'heic' => 'image/heic',
    'mov' => 'video/quicktime',
    'mp4' => 'video/mp4',
    _ => fallback,
  };
}

/// A file ready to send: its bytes, type and (for voice and video) length.
class OutgoingMedia {
  OutgoingMedia(this.bytes, this.contentType, {this.durationS, this.caption = ''});
  final List<int> bytes;
  final String contentType;
  final int? durationS;
  final String caption;
  String get kind => contentType.startsWith('audio/') ? 'voice' : contentType.startsWith('image/') ? 'image' : 'video';
}

const maxMediaBytes = 50 * 1024 * 1024;

/// Uploads the file to the chat's private storage and sends it as a message.
Future<Map<String, dynamic>> sendMedia(WidgetRef ref, String conversationId, String clientId, OutgoingMedia m) async {
  final api = ref.read(apiProvider);
  final up = await api.post('/conversations/$conversationId/attachments', {'contentType': m.contentType, 'bytes': m.bytes.length}) as Map;
  await api.uploadTo(up['uploadUrl'] as String, m.bytes, m.contentType);
  return await api.post('/conversations/$conversationId/messages', {
    'clientId': clientId,
    'body': m.caption,
    'attachment': {'path': up['path'], 'contentType': m.contentType, 'bytes': m.bytes.length, 'durationS': m.durationS},
  }) as Map<String, dynamic>;
}

/// Photo, video or form-check video from the camera or gallery.
Future<OutgoingMedia?> pickMedia(BuildContext context, WidgetRef ref) async {
  final lang = ref.read(langProvider);
  final choice = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(
          leading: const Icon(Icons.sports_gymnastics, color: GM.accent),
          title: Text(tr(lang, 'فيديو تكنيك للكوتش', 'Form check video')),
          subtitle: Text(tr(lang, 'صوّر نفسك وانت بتلعب التمرين', 'Film yourself doing the exercise')),
          onTap: () => Navigator.pop(ctx, 'form'),
        ),
        ListTile(leading: const Icon(Icons.videocam_outlined), title: Text(tr(lang, 'صوّر فيديو', 'Record a video')), onTap: () => Navigator.pop(ctx, 'video_camera')),
        ListTile(leading: const Icon(Icons.video_library_outlined), title: Text(tr(lang, 'فيديو من المعرض', 'Video from gallery')), onTap: () => Navigator.pop(ctx, 'video_gallery')),
        ListTile(leading: const Icon(Icons.photo_camera_outlined), title: Text(tr(lang, 'صورة', 'Photo')), onTap: () => Navigator.pop(ctx, 'photo_camera')),
        ListTile(leading: const Icon(Icons.photo_library_outlined), title: Text(tr(lang, 'صورة من المعرض', 'Photo from gallery')), onTap: () => Navigator.pop(ctx, 'photo_gallery')),
      ]),
    ),
  );
  if (choice == null || !context.mounted) return null;
  var caption = '';
  if (choice == 'form') {
    final ctl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(lang, 'تمرين إيه؟', 'Which exercise?')),
        content: TextField(controller: ctl, autofocus: true, maxLength: 60, decoration: InputDecoration(hintText: tr(lang, 'سكوات، ديدليفت، بنش...', 'Squat, deadlift, bench...'))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(tr(lang, 'إلغاء', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: Text(tr(lang, 'صوّر', 'Record'))),
        ],
      ),
    );
    ctl.dispose();
    if (name == null || !context.mounted) return null;
    caption = name.isEmpty ? tr(lang, '🎥 فيديو تكنيك', '🎥 Form check') : tr(lang, '🎥 فيديو تكنيك: $name', '🎥 Form check: $name');
  }
  final picker = ImagePicker();
  final XFile? f;
  try {
    f = switch (choice) {
      'photo_camera' => await picker.pickImage(source: ImageSource.camera, maxWidth: 1600, imageQuality: 80),
      'photo_gallery' => await picker.pickImage(source: ImageSource.gallery, maxWidth: 1600, imageQuality: 80),
      'video_gallery' => await picker.pickVideo(source: ImageSource.gallery),
      _ => await picker.pickVideo(source: ImageSource.camera, maxDuration: const Duration(seconds: 60)),
    };
  } catch (e) {
    if (context.mounted) showError(context, ref, e);
    return null;
  }
  if (f == null) return null;
  final bytes = await f.readAsBytes();
  if (bytes.length > maxMediaBytes) {
    if (context.mounted) toast(context, tr(lang, 'الملف أكبر من 50 ميجا. صوّر فيديو أقصر.', 'The file is over 50 MB. Record a shorter video.'));
    return null;
  }
  final isVideo = choice.startsWith('video') || choice == 'form';
  return OutgoingMedia(bytes, f.mimeType ?? _mimeFor(f.name, isVideo ? 'video/mp4' : 'image/jpeg'), caption: caption);
}

/// Records a voice note: a bar with a timer, cancel and send.
class VoiceRecorderBar extends ConsumerStatefulWidget {
  const VoiceRecorderBar({super.key, required this.onDone, required this.onCancel});
  final void Function(OutgoingMedia m) onDone;
  final VoidCallback onCancel;
  @override
  ConsumerState<VoiceRecorderBar> createState() => _VoiceRecorderBarState();
}

class _VoiceRecorderBarState extends ConsumerState<VoiceRecorderBar> {
  final _rec = AudioRecorder();
  final _watch = Stopwatch();
  Timer? _tick;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final lang = ref.read(langProvider);
    try {
      if (!await _rec.hasPermission()) {
        if (mounted) toast(context, tr(lang, 'محتاجين إذن المايك عشان تسجّل', 'Allow the microphone to record'));
        widget.onCancel();
        return;
      }
      final path = kIsWeb ? '' : '${(await getTemporaryDirectory()).path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
      await _rec.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, numChannels: 1), path: path);
      _watch.start();
      _tick = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (!mounted) return;
        setState(() {});
        if (_watch.elapsed.inSeconds >= 300) _send(); // 5 minutes at most
      });
      if (mounted) setState(() => _ready = true);
    } catch (e) {
      if (mounted) showError(context, ref, e);
      widget.onCancel();
    }
  }

  Future<void> _send() async {
    _tick?.cancel();
    _watch.stop();
    final secs = _watch.elapsed.inSeconds;
    final path = await _rec.stop();
    if (path == null || secs < 1) {
      widget.onCancel();
      return;
    }
    final bytes = await XFile(path).readAsBytes();
    widget.onDone(OutgoingMedia(bytes, kIsWeb ? 'audio/webm' : 'audio/mp4', durationS: secs));
  }

  Future<void> _cancel() async {
    _tick?.cancel();
    await _rec.cancel();
    widget.onCancel();
  }

  @override
  void dispose() {
    _tick?.cancel();
    _rec.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(langProvider);
    return Row(children: [
      IconButton(tooltip: tr(lang, 'إلغاء', 'Cancel'), onPressed: _cancel, icon: const Icon(Icons.delete_outline)),
      const Icon(Icons.fiber_manual_record, color: Color(0xFFFF5A5A), size: 14),
      const SizedBox(width: 8),
      Expanded(child: Text(_ready ? '${tr(lang, 'بيسجّل', 'Recording')} ${mmss(_watch.elapsed.inSeconds)}' : '…', style: const TextStyle(fontWeight: FontWeight.w700))),
      IconButton.filled(tooltip: tr(lang, 'ابعت', 'Send'), onPressed: _ready ? _send : null, icon: const Icon(Icons.send)),
    ]);
  }
}

/// A voice note in a bubble: play, pause and how far along it is.
class VoiceNote extends StatefulWidget {
  const VoiceNote({super.key, required this.url, this.durationS});
  final String? url;
  final int? durationS;
  @override
  State<VoiceNote> createState() => _VoiceNoteState();
}

class _VoiceNoteState extends State<VoiceNote> {
  AudioPlayer? _player;
  final _subs = <StreamSubscription<Object?>>[];
  bool _playing = false;
  Duration _pos = Duration.zero;

  Future<void> _toggle() async {
    if (widget.url == null) return;
    var p = _player;
    if (p == null) {
      p = _player = AudioPlayer();
      _subs
        ..add(p.onPositionChanged.listen((d) => mounted ? setState(() => _pos = d) : null))
        ..add(p.onPlayerStateChanged.listen((s) => mounted ? setState(() => _playing = s == PlayerState.playing) : null))
        ..add(p.onPlayerComplete.listen((_) => mounted ? setState(() => _pos = Duration.zero) : null));
    }
    if (_playing) {
      await p.pause();
    } else {
      await p.play(UrlSource(widget.url!));
    }
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.durationS ?? 0;
    final progress = total == 0 ? 0.0 : (_pos.inMilliseconds / (total * 1000)).clamp(0.0, 1.0);
    return SizedBox(
      width: 220,
      child: Row(children: [
        IconButton(onPressed: _toggle, icon: Icon(_playing ? Icons.pause_circle_filled : Icons.play_circle_filled, size: 34, color: GM.accent)),
        Expanded(child: LinearProgressIndicator(value: progress, minHeight: 4, backgroundColor: GM.surfaceHigh, color: GM.accent)),
        const SizedBox(width: 8),
        Text(mmss(_playing || _pos > Duration.zero ? _pos.inSeconds : total), style: const TextStyle(fontSize: 12)),
      ]),
    );
  }
}

/// What a message's attachment looks like inside its bubble.
class AttachmentView extends ConsumerWidget {
  const AttachmentView({super.key, required this.kind, required this.url, this.durationS});
  final String kind;
  final String? url;
  final int? durationS;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    void open() {
      if (url != null) launchUrl(Uri.parse(url!), mode: LaunchMode.externalApplication);
    }

    return switch (kind) {
      'voice' => VoiceNote(url: url, durationS: durationS),
      'image' => GestureDetector(
          onTap: open,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: url == null
                ? const SizedBox(width: 200, height: 140, child: Icon(Icons.broken_image_outlined))
                : Image.network(url!, width: 220, fit: BoxFit.cover, errorBuilder: (_, _, _) => const SizedBox(width: 200, height: 140, child: Icon(Icons.broken_image_outlined))),
          ),
        ),
      _ => InkWell(
          onTap: open,
          child: Container(
            width: 220,
            height: 120,
            decoration: BoxDecoration(color: Colors.black26, borderRadius: BorderRadius.circular(10)),
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              const Icon(Icons.play_circle_outline, size: 44),
              Text(tr(lang, 'شغّل الفيديو', 'Play video'), style: const TextStyle(fontSize: 12)),
            ]),
          ),
        ),
    };
  }
}
