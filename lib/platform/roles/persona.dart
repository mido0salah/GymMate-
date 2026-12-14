import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Which side of GymMate the person opens: each has its own tabs and tools.
enum Persona { member, coach, owner, sales }

class PersonaNotifier extends AsyncNotifier<Persona?> {
  static const key = 'app.persona';

  @override
  Future<Persona?> build() async {
    final saved = (await SharedPreferences.getInstance()).getString(key);
    return Persona.values.where((p) => p.name == saved).firstOrNull;
  }

  /// Saves the choice; null goes back to the role picker.
  Future<void> choose(Persona? p) async {
    final prefs = await SharedPreferences.getInstance();
    if (p == null) {
      await prefs.remove(key);
    } else {
      await prefs.setString(key, p.name);
    }
    state = AsyncData(p);
  }
}

final personaProvider = AsyncNotifierProvider<PersonaNotifier, Persona?>(PersonaNotifier.new);
