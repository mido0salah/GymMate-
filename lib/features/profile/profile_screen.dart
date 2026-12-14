import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers.dart';
import '../../core/legal/legal_links.dart';
import '../onboarding/profile_setup_screen.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final s = ref.read(stringsProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.deleteAccount),
        content: Text(s.deleteAccountConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(s.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(s.confirm)),
        ],
      ),
    );
    if (ok != true) return;
    final user = ref.read(authRepoProvider).currentUser;
    if (user == null) return;
    try {
      await ref.read(userRepoProvider).deleteAccount(user);
    } on FirebaseAuthException catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final p = ref.watch(profileProvider).value;
    if (p == null) return const Center(child: CircularProgressIndicator());
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        ListTile(
          leading: const CircleAvatar(child: Icon(Icons.person)),
          title: Text(p.name),
          subtitle: Text(ref.read(authRepoProvider).currentUser?.email ?? ''),
          trailing: IconButton(
            icon: const Icon(Icons.edit),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => ProfileSetupScreen(existing: p)),
            ),
          ),
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.qr_code_2),
          title: Text(s.myGym),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => context.push('/my-gym'),
        ),
        ListTile(
          leading: const Icon(Icons.storefront),
          title: Text(s.gymDashboard),
          subtitle: Text(s.gymDashboardSub),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => context.push('/gym'),
        ),
        ListTile(
          leading: const Icon(Icons.sports),
          title: Text(s.coachDashboard),
          subtitle: Text(s.coachDashboardSub),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => context.push('/coach'),
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.language),
          title: Text(s.language),
          trailing: SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'ar', label: Text('عربي')),
              ButtonSegment(value: 'en', label: Text('EN')),
            ],
            selected: {p.languageCode},
            onSelectionChanged: (v) =>
                ref.read(userRepoProvider).saveProfile(p.copyWith(languageCode: v.first)),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.privacy_tip_outlined),
          title: Text(s.privacyPolicy),
          trailing: const Icon(Icons.open_in_new),
          onTap: () => LegalLinks.open(LegalLinks.privacy),
        ),
        ListTile(
          leading: const Icon(Icons.description_outlined),
          title: Text(s.terms),
          trailing: const Icon(Icons.open_in_new),
          onTap: () => LegalLinks.open(LegalLinks.terms),
        ),
        const Divider(),
        ListTile(
          leading: const Icon(Icons.logout),
          title: Text(s.signOut),
          onTap: () => ref.read(authRepoProvider).signOut(),
        ),
        ListTile(
          leading: Icon(Icons.delete_forever, color: Theme.of(context).colorScheme.error),
          title: Text(s.deleteAccount, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          onTap: () => _delete(context, ref),
        ),
      ],
    );
  }
}
