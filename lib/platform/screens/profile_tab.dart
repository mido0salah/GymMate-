import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../coach/coach_dashboard.dart';
import '../gym/gym_dashboard.dart';
import '../gym/my_gym_screen.dart';
import '../state.dart';
import '../ui.dart';
import 'profile_setup_screen.dart';
import 'privacy_screen.dart';
import '../admin/admin_console.dart';
import '../corporate/corporate.dart' show CorporateManagerLinks;
import '../pass/pass.dart';
import '../payments/payments.dart';
import '../premium/premium.dart';
import '../shop/shop.dart';
import '../community/community.dart';
import '../roles/persona.dart';

class ProfileTab extends ConsumerWidget {
  const ProfileTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lang = ref.watch(langProvider);
    final me = ref.watch(meProvider).value;
    final session = ref.watch(sessionProvider).value;
    if (me == null) return const SizedBox.shrink();
    final roles = me.roles.toSet();
    return ListView(padding: const EdgeInsets.all(16), children: [
      ListTile(
        leading: CircleAvatar(child: Text(me.displayName.isEmpty ? '?' : me.displayName.characters.first)),
        title: Text(me.displayName, style: Theme.of(context).textTheme.titleLarge),
        subtitle: Text(me.email ?? ''),
      ),
      const SizedBox(height: 8),
      const PremiumCard(),
      Card(
        child: Column(children: [
          ListTile(
            leading: const Icon(Icons.edit_outlined),
            title: Text(tr(lang, 'تعديل بياناتي', 'Edit my profile')),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ProfileSetupScreen(editing: true))),
          ),
          ListTile(
            leading: const Icon(Icons.swap_horiz),
            title: Text(tr(lang, 'غيّر دورك', 'Switch role')),
            subtitle: Text(tr(lang, 'متدرب، كوتش، صاحب جيم، أو سيلز', 'Member, coach, gym owner or sales')),
            onTap: () {
              Navigator.of(context).popUntil((r) => r.isFirst);
              ref.read(personaProvider.notifier).choose(null);
            },
          ),
          ListTile(
            leading: const Icon(Icons.translate),
            title: Text(tr(lang, 'English', 'العربية')),
            onTap: () async {
              try {
                await ref.read(apiProvider).patch('/me/profile', {'language': lang == 'ar' ? 'en' : 'ar'});
                ref.invalidate(meProvider);
              } catch (e) {
                if (context.mounted) showError(context, ref, e);
              }
            },
          ),
        ]),
      ),
      Card(
        child: ListTile(
          leading: const Icon(Icons.sports),
          title: Text(me.isCoach ? tr(lang, 'لوحة الكوتش', 'Coach dashboard') : tr(lang, 'اشتغل ككوتش على GymMate', 'Coach on GymMate')),
          subtitle: Text(me.isCoach
              ? tr(lang, 'عملائك، الطلبات، المتابعات والشات', 'Clients, requests, check-ins and chat')
              : tr(lang, 'اعمل بروفايل كوتش واستقبل عملاء', 'Create a coach profile and take clients')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CoachDashboard())),
        ),
      ),
      Card(
        child: ListTile(
          leading: const Icon(Icons.card_membership),
          title: Text(tr(lang, 'الجيم بتاعي', 'My gym')),
          subtitle: Text(tr(lang, 'اشتراكك وكود الدخول', 'Your membership and entry code')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MyGymScreen())),
        ),
      ),
      Card(
        child: ListTile(
          leading: const Icon(Icons.confirmation_number_outlined),
          title: const Text('GymMate Pass'),
          subtitle: Text(tr(lang, 'اشتراك واحد لجيمات كتير', 'One pass, many gyms')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PassScreen())),
        ),
      ),
      const CorporateManagerLinks(),
      Card(
        child: ListTile(
          leading: const Icon(Icons.receipt_long),
          title: Text(tr(lang, 'مدفوعاتي', 'My payments')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const MyOrdersScreen())),
        ),
      ),
      Card(
        child: ListTile(
          leading: const Icon(Icons.groups_outlined),
          title: Text(tr(lang, 'المجتمع', 'Community')),
          subtitle: Text(tr(lang, 'شارك تمارينك وتابع ناس', 'Share workouts and follow people')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CommunityScreen())),
        ),
      ),
      Card(
        child: ListTile(
          leading: const Icon(Icons.shopping_bag_outlined),
          title: Text(tr(lang, 'متجر المكملات', 'Supplements shop')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ShopScreen())),
        ),
      ),
      Card(
        child: ListTile(
          leading: const Icon(Icons.storefront_outlined),
          title: Text(roles.contains('supplement_seller') ? tr(lang, 'متجري', 'My store') : tr(lang, 'بيع في المتجر', 'Sell in the shop')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SellerScreen())),
        ),
      ),
      if (roles.intersection({'super_admin', 'support_admin'}).isNotEmpty)
        Card(
          child: ListTile(
            leading: const Icon(Icons.admin_panel_settings_outlined),
            title: Text(tr(lang, 'لوحة الإدارة', 'Admin console')),
            subtitle: Text(tr(lang, 'البلاغات والكوتشات والبايعين والتحويلات', 'Reports, coaches, sellers and payouts')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AdminConsole())),
          ),
        ),
      if (roles.intersection({'gym_owner', 'gym_manager', 'receptionist', 'branch_manager', 'gym_coach'}).isNotEmpty)
        Card(
          child: ListTile(
            leading: const Icon(Icons.store),
            title: Text(tr(lang, 'لوحة الجيم', 'Gym dashboard')),
            subtitle: Text(tr(lang, 'الأعضاء والاشتراكات والحضور', 'Members, memberships and check-ins')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const GymDashboard())),
          ),
        ),
      const SizedBox(height: 8),
      Card(
        child: Column(children: [
          // Only dev builds, where the server is typed in at sign-in.
          if (defaultApiUrl.isEmpty)
            ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: Text(tr(lang, 'السيرفر', 'Server')),
              subtitle: Text(session?.baseUrl ?? ''),
            ),
          ListTile(
            leading: const Icon(Icons.privacy_tip_outlined),
            title: Text(tr(lang, 'الخصوصية وبياناتي', 'Privacy and my data')),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const PrivacyScreen())),
          ),
          for (final (path, icon, ar, en) in [
            ('privacy', Icons.policy_outlined, 'سياسة الخصوصية', 'Privacy policy'),
            ('terms', Icons.gavel_outlined, 'الشروط والأحكام', 'Terms of use'),
          ])
            ListTile(
              leading: Icon(icon),
              title: Text(tr(lang, ar, en)),
              trailing: const Icon(Icons.open_in_new, size: 18),
              onTap: () => ref.read(urlOpenerProvider)(Uri.parse('${(session?.baseUrl ?? defaultApiUrl).replaceAll(RegExp(r'/+$'), '')}/$path')),
            ),
          ListTile(
            leading: const Icon(Icons.logout),
            title: Text(tr(lang, 'خروج', 'Sign out')),
            onTap: () => ref.read(sessionProvider.notifier).signOut(),
          ),
        ]),
      ),
      const SizedBox(height: 16),
      Text(
        tr(lang, 'GymMate مش بديل عن الدكتور. استشير دكتور قبل أي برنامج تمارين أو نظام أكل.',
            'GymMate is not a substitute for a doctor. Consult one before starting any workout or diet program.'),
        style: Theme.of(context).textTheme.bodySmall,
        textAlign: TextAlign.center,
      ),
    ]);
  }
}
