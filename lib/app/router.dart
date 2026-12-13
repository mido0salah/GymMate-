import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/auth/sign_in_screen.dart';
import '../features/coach/coach_dashboard_screen.dart';
import '../features/gym/gym_home_screen.dart';
import '../features/gym/my_gym_screen.dart';
import '../features/home/home_shell.dart';
import '../features/onboarding/profile_setup_screen.dart';
import '../features/splits/split_detail_screen.dart';
import '../features/workout/workout_screen.dart';
import 'providers.dart';

/// Bridges Riverpod auth/profile state to GoRouter redirects.
class _RouterRefresh extends ChangeNotifier {
  _RouterRefresh(Ref ref) {
    ref.listen(authStateProvider, (_, _) => notifyListeners());
    ref.listen(profileProvider, (_, _) => notifyListeners());
  }
}

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = _RouterRefresh(ref);
  ref.onDispose(refresh.dispose);

  return GoRouter(
    initialLocation: '/',
    refreshListenable: refresh,
    redirect: (context, state) {
      final auth = ref.read(authStateProvider);
      final profile = ref.read(profileProvider);
      if (auth.isLoading) return '/splash';
      final loc = state.matchedLocation;
      if (auth.value == null) return loc == '/sign-in' ? null : '/sign-in';
      if (profile.isLoading) return '/splash';
      if (profile.value == null) return loc == '/setup' ? null : '/setup';
      if (loc == '/sign-in' || loc == '/setup' || loc == '/splash') return '/';
      return null;
    },
    routes: [
      GoRoute(path: '/splash', builder: (_, _) => const _Splash()),
      GoRoute(path: '/sign-in', builder: (_, _) => const SignInScreen()),
      GoRoute(path: '/setup', builder: (_, _) => const ProfileSetupScreen()),
      GoRoute(path: '/', builder: (_, _) => const HomeShell()),
      GoRoute(path: '/gym', builder: (_, _) => const GymHomeScreen()),
      GoRoute(path: '/my-gym', builder: (_, _) => const MyGymScreen()),
      GoRoute(path: '/coach', builder: (_, _) => const CoachDashboardScreen()),
      GoRoute(
        path: '/split/:id',
        builder: (_, s) => SplitDetailScreen(splitId: s.pathParameters['id']!),
      ),
      GoRoute(
        path: '/split/:id/day/:day',
        builder: (_, s) => WorkoutScreen(
          splitId: s.pathParameters['id']!,
          dayIndex: int.parse(s.pathParameters['day']!),
        ),
      ),
    ],
  );
});

class _Splash extends StatelessWidget {
  const _Splash();
  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}
