import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'l10n/strings.dart';
import 'models/user_profile.dart';

// Providers that the shared screens (camera coach, nutrition) read. The app
// points them at the signed-in account in `platformOverrides`.

/// UI language code, 'ar' or 'en'.
final langCodeProvider = Provider<String>((_) => 'ar');

/// The signed-in member's body profile, or null before it's filled in.
final profileProvider = Provider<UserProfile?>((_) => null);

final stringsProvider = Provider((ref) => S(ref.watch(langCodeProvider)));
