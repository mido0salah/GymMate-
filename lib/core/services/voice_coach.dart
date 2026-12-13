import 'package:flutter_tts/flutter_tts.dart';

import '../../features/workout/pose/rep_counter.dart';
import '../l10n/strings.dart';

/// Speaks rep counts and form cues so the user doesn't need to look at the
/// screen. Avoids repeating the same cue too often.
class VoiceCoach {
  VoiceCoach(this.s);

  final S s;
  final FlutterTts _tts = FlutterTts();
  DateTime _lastCue = DateTime.fromMillisecondsSinceEpoch(0);
  bool enabled = true;

  Future<void> init() async {
    await _tts.setLanguage(s.isAr ? 'ar-EG' : 'en-US');
    await _tts.setSpeechRate(0.5);
    await _tts.awaitSpeakCompletion(false);
  }

  Future<void> onRep(RepEvent e) async {
    if (!enabled) return;
    if (e.goodForm) {
      await _tts.speak(s.repSpoken(e.count));
      return;
    }
    final now = DateTime.now();
    final cue = s.issue(e.issues.first);
    if (now.difference(_lastCue).inSeconds >= 4) {
      _lastCue = now;
      await _tts.speak('${s.repSpoken(e.count)}. $cue');
    } else {
      await _tts.speak(s.repSpoken(e.count));
    }
  }

  Future<void> say(String text) async {
    if (enabled) await _tts.speak(text);
  }

  Future<void> dispose() => _tts.stop();
}
