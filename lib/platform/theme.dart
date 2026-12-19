import 'package:material_ui/material_ui.dart';

/// GymMate's look: neutral near-black ground, raised dark cards, one bright lime accent.
class GM {
  static const bg = Color(0xFF131313);
  static const surface = Color(0xFF1B1B1B);
  static const surfaceHigh = Color(0xFF262626);
  static const border = Color(0xFF2A2A2A);
  static const nav = Color(0xFF1B1B1B);
  static const text = Color(0xFFF2F4F7);
  static const muted = Color(0xFFA8A8AD);
  static const faint = Color(0xFF8A8A90);
  static const accent = Color(0xFFCDFF09);
  static const onAccent = Color(0xFF131313);
  static const good = Color(0xFF4DD4AC);
  static const goodBg = Color(0xFF12302A);
  static const warn = Color(0xFFFFAA5C);
  static const warnBg = Color(0xFF33240F);
  static const blue = Color(0xFF6FA8FF);
  static const pink = Color(0xFFE79BFF);

  static ThemeData theme() {
    final scheme = ColorScheme.fromSeed(seedColor: accent, brightness: Brightness.dark).copyWith(
      primary: accent,
      onPrimary: onAccent,
      secondary: good,
      surface: bg,
      onSurface: text,
      surfaceContainerHighest: surfaceHigh,
      surfaceContainerHigh: surface,
      surfaceContainer: surface,
      surfaceContainerLow: surface,
      outlineVariant: border,
    );
    final base = ThemeData(colorScheme: scheme, brightness: Brightness.dark, useMaterial3: true);
    final shape16 = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
    return base.copyWith(
      scaffoldBackgroundColor: bg,
      textTheme: base.textTheme.apply(bodyColor: text, displayColor: text).copyWith(
            headlineSmall: base.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800, color: text),
            titleLarge: base.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800, color: text),
            titleMedium: base.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: text),
            bodySmall: base.textTheme.bodySmall?.copyWith(color: muted),
          ),
      appBarTheme: const AppBarTheme(backgroundColor: bg, surfaceTintColor: Colors.transparent, elevation: 0, centerTitle: false,
          titleTextStyle: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: text)),
      cardTheme: CardThemeData(color: surface, elevation: 0, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)), margin: const EdgeInsets.symmetric(vertical: 5)),
      listTileTheme: const ListTileThemeData(iconColor: muted),
      dividerTheme: const DividerThemeData(color: border, space: 1),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: border, width: 1.5)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: border, width: 1.5)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: accent, width: 1.5)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: onAccent,
          minimumSize: const Size.fromHeight(52),
          textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
          shape: shape16,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(foregroundColor: text, side: const BorderSide(color: border, width: 1.5), minimumSize: const Size(0, 48), shape: shape16),
      ),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: accent)),
      chipTheme: base.chipTheme.copyWith(backgroundColor: surface, side: const BorderSide(color: border), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(99))),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: nav,
        indicatorColor: accent.withValues(alpha: 0.16),
        surfaceTintColor: Colors.transparent,
        height: 70,
        iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(color: s.contains(WidgetState.selected) ? accent : faint)),
        labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
              fontSize: 12,
              fontWeight: s.contains(WidgetState.selected) ? FontWeight.w800 : FontWeight.w500,
              color: s.contains(WidgetState.selected) ? accent : faint,
            )),
      ),
      navigationRailTheme: const NavigationRailThemeData(backgroundColor: nav, selectedIconTheme: IconThemeData(color: accent), indicatorColor: Color(0x29CDFF09)),
      tabBarTheme: const TabBarThemeData(labelColor: accent, unselectedLabelColor: faint, indicatorColor: accent, dividerColor: border),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(backgroundColor: accent, foregroundColor: onAccent),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    );
  }
}

/// A small rounded label, like "quiet now" or "new".
class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, this.fg = GM.text, this.bg = GM.surfaceHigh});
  final String text;
  final Color fg, bg;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(99)),
        child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg)),
      );
}

/// A rounded dark panel; tappable when [onTap] is set.
class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.onTap, this.color = GM.surface, this.padding = const EdgeInsets.all(16), this.border});
  final Widget child;
  final VoidCallback? onTap;
  final Color color;
  final EdgeInsets padding;
  final Color? border;
  @override
  Widget build(BuildContext context) => Material(
        color: color,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: border == null ? BorderSide.none : BorderSide(color: border!, width: 1.5)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
      );
}

/// A number with a label under it, for dashboard grids.
class Metric extends StatelessWidget {
  const Metric(this.label, this.value, {super.key, this.note, this.noteColor = GM.faint});
  final String label, value;
  final String? note;
  final Color noteColor;
  @override
  Widget build(BuildContext context) => Panel(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: const TextStyle(fontSize: 12, color: GM.muted), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 2),
          FittedBox(fit: BoxFit.scaleDown, alignment: AlignmentDirectional.centerStart, child: Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800))),
          if (note != null) Text(note!, style: TextStyle(fontSize: 11, color: noteColor), maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      );
}

/// Section heading with an optional link on the far side.
class Heading extends StatelessWidget {
  const Heading(this.text, {super.key, this.action, this.onAction});
  final String text;
  final String? action;
  final VoidCallback? onAction;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 8),
        child: Row(children: [
          Expanded(child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          if (action != null) TextButton(onPressed: onAction, child: Text(action!, style: const TextStyle(fontWeight: FontWeight.w700))),
        ]),
      );
}

/// The floating bottom bar: a rounded dark pill where the open tab grows into
/// a lime capsule with its name, and the other tabs show only their icon.
/// Takes the same [NavigationDestination]s as [NavigationBar].
class PillNavBar extends StatelessWidget {
  const PillNavBar({super.key, required this.selectedIndex, required this.onDestinationSelected, required this.destinations});
  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<NavigationDestination> destinations;

  @override
  Widget build(BuildContext context) => SafeArea(
        top: false,
        child: Container(
          margin: const EdgeInsets.fromLTRB(14, 4, 14, 10),
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: GM.nav,
            borderRadius: BorderRadius.circular(32),
            border: Border.all(color: GM.border),
            boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, 6))],
          ),
          child: Row(children: [
            for (var i = 0; i < destinations.length; i++)
              Expanded(
                flex: i == selectedIndex ? 3 : 1,
                child: _PillNavItem(destination: destinations[i], selected: i == selectedIndex, onTap: () => onDestinationSelected(i)),
              ),
          ]),
        ),
      );
}

class _PillNavItem extends StatelessWidget {
  const _PillNavItem({required this.destination, required this.selected, required this.onTap});
  final NavigationDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final icon = IconTheme.merge(
      data: IconThemeData(color: selected ? GM.onAccent : GM.faint, size: 22),
      child: selected ? destination.selectedIcon ?? destination.icon : destination.icon,
    );
    return Tooltip(
      message: destination.label,
      child: Semantics(
        selected: selected,
        button: true,
        label: destination.label,
        excludeSemantics: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(26),
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOut,
            height: 46,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(color: selected ? GM.accent : Colors.transparent, borderRadius: BorderRadius.circular(26)),
            child: Padding(
              // Not animated: a tab that just lost focus is narrow at once.
              padding: EdgeInsets.symmetric(horizontal: selected ? 12 : 0),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                icon,
                if (selected) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(destination.label,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: GM.onAccent)),
                  ),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
