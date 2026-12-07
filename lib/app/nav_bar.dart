import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;

import '../components/icon.dart';
import '../components/page_pop_scope.dart';
import '../components/sensitive_surface.dart';
import '../services/localization/l10n.dart';
import '../theme/theme.dart';

enum FlipperRootTab { device, archive, apps, tools }

/// What the device tab's icon says about the link, in constant space.
///
/// Four classes over the eight states `_AppShellState._deviceLabel` spells,
/// and deliberately coarser than those: a dot cannot carry eight meanings,
/// and the eight are still announced in full through the tab's semantics
/// label and shown as words on the device screen itself.
///
/// The tab used to carry the state *as its label*, which is why this exists.
/// A status is a sentence in several locales - German's `deviceStateConnecting`
/// is "Verbindung wird hergestellt", 131 dp of it - so the label was drawn
/// shrunk to whatever a quarter of the bar allowed, and a raised text-size
/// setting then bought that one label almost nothing: it raised the size the
/// label was *measured* at, not the size it was *drawn* at. The three ways
/// out were weighed in #429; this is the one that makes the slot's width stop
/// mattering, because a noun fits at any scaler.
enum DeviceTabStatus {
  /// No Flipper, or one that is not connected.
  absent,

  /// Connecting, recovering, or collecting what it needs after arriving.
  working,

  /// Connected, with nothing outstanding.
  ready,

  /// In DFU. Not an error, but not a Flipper the app can talk to either.
  attention,
}

/// One button of the wide window's side bar: a destination, or, with
/// [filled], the update badge. [color] is the selected pill's tint, or the
/// solid fill when [filled]; the caller colours [icon].
class FlipperRailItem {
  const FlipperRailItem({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.selected = false,
    this.filled = false,
    this.detail,
  }) : assert(!(filled && selected), 'a filled item is not a destination');

  final Widget icon;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  /// What the item is called: drawn beside [icon] while the bar is expanded,
  /// and, with [detail] after it, the button's tooltip while it is not and
  /// what a screen reader says for it either way, in place of anything [icon]
  /// says.
  ///
  /// It used to be optional, and every destination left it out: the bar was
  /// fourteen icons with no text, no tooltip and nothing for a screen reader,
  /// so the only way to learn what one was for was to open it.
  final String label;

  /// A line or two under [label] while the bar is expanded, and said after it
  /// always. The device destination's link state: the dot on its icon draws
  /// that in four classes, and this spells all eight.
  final String? detail;

  /// Drawn on solid [color] rather than a tint of it: for the one button in
  /// the bar that is there to be noticed, not navigated to - the update
  /// badge. A tint would read as a second selected tab.
  final bool filled;

  /// What a screen reader says, and the tooltip of a collapsed bar.
  String get announcement {
    final detail = this.detail;
    return detail == null ? label : '$label, $detail';
  }
}

/// Side bar destinations drawn together, with a divider between one group
/// and the next.
class FlipperRailGroup {
  const FlipperRailGroup(this.items, {this.title});

  final List<FlipperRailItem> items;

  /// Drawn over the group in place of the divider while the bar shows names.
  /// A collapsed bar has no room for it and keeps the divider.
  final String? title;
}

/// Root chrome around the tab bodies. A window wider than it is tall gets the
/// side bar; anything else keeps the mobile bottom bar with its four labelled
/// tabs.
///
/// The side bar shows each destination's name beside its icon while the
/// window has room for it and the user has not folded the names away; the
/// button at its top does that, and [onRailExpandedChanged] is how the
/// choice reaches whoever remembers it. A window too narrow for the names
/// keeps the icons, and the same button opens the names over the page
/// instead.
class FlipperRootScaffold extends StatefulWidget {
  const FlipperRootScaffold({
    super.key,
    required this.child,
    required this.currentTab,
    required this.onTabSelected,
    required this.deviceLabel,
    required this.deviceStatus,
    required this.railGroups,
    required this.railExpanded,
    required this.onRailExpandedChanged,
    this.railFooter,
  });

  final Widget child;
  final FlipperRootTab currentTab;
  final ValueChanged<FlipperRootTab> onTabSelected;

  /// The link state as a sentence. No longer the device tab's label - it is
  /// what the tab *announces*, which is where the eight states survive now
  /// that the visible label is a noun. See [DeviceTabStatus].
  ///
  /// The side bar draws it too, under the device destination's name while
  /// the names are shown, so a wide window says whether a Flipper is
  /// connected from every page and not only from the device page.
  final String deviceLabel;

  /// The same state as the dot on the device tab's icon, in either bar.
  final DeviceTabStatus deviceStatus;

  /// The side bar's destinations below the device one, which this builds
  /// itself from [currentTab] and the two values above, as the bottom bar
  /// builds its device tab.
  final List<FlipperRailGroup> railGroups;

  /// Whether the user wants the side bar's names shown. What it draws also
  /// depends on the window: see [canExpandRail].
  final bool railExpanded;

  /// Called with the opposite of [railExpanded] when the button at the top of
  /// the side bar is pressed in a window wide enough for the names.
  final ValueChanged<bool> onRailExpandedChanged;

  /// Pinned to the foot of the rail, outside the destinations' scroll, for
  /// something that is not a destination of its own - the update badge, which
  /// comes and goes with what a check found, and has to be in view without
  /// scrolling to be seen at all. The mobile bar has no equivalent and draws
  /// nothing for it.
  final Widget? railFooter;

  /// The narrowest window whose side bar may show names, between the screen's
  /// cutouts.
  ///
  /// With the names shown the bar is [_SideRail.expandedWidth] wide, and 800
  /// leaves the page about 580 - wider than any phone the pages are laid out
  /// for, and past the 560 at which the device page switches to its wide
  /// header. It is also macOS's default window width, so a Mac window opens
  /// with the names. Below it the bar keeps its icons and the button at its
  /// top opens the names over the page.
  ///
  /// **The insets come off first**, because the bar adds the left one to its
  /// own width and the right one is the page's to clear: a phone 852 long held
  /// sideways, with 59 of cutout either side, would otherwise pass and leave
  /// its page about 513. So most phones held sideways get the drawer, and
  /// only the longest of them the names.
  static const double expandableRailWidth = 800;

  static bool isWide(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width > size.height;
  }

  /// Whether a wide window has room for the side bar's names. See
  /// [expandableRailWidth].
  static bool canExpandRail(BuildContext context) =>
      MediaQuery.sizeOf(context).width -
          MediaQuery.paddingOf(context).horizontal >=
      expandableRailWidth;

  @override
  State<FlipperRootScaffold> createState() => _FlipperRootScaffoldState();
}

class _FlipperRootScaffoldState extends State<FlipperRootScaffold> {
  /// Whether the drawer is out, for the pages that refuse back: see
  /// [PagePopScope]. The scaffold reports it as the drawer opens and closes.
  final _drawerOpen = ValueNotifier<bool>(false);

  /// Also tells Android whether back is the app's to handle.
  ///
  /// **Opening a drawer does not say so by itself.** It closes on back through
  /// an entry on the route, and adding one sends no `NavigationNotification` -
  /// only a route pushed or popped, or a `PopScope` changing its mind, does.
  /// On Android 16 the system then keeps back for itself whenever nothing else
  /// on the route had claimed it, and back with the drawer out sent the app
  /// to the home screen, the drawer still open on return.
  ///
  /// `false` is a question more than a claim: a pushed route makes the
  /// `Navigator` rewrite it to `true` on its way up, and so does the drawer's
  /// entry while it is still on the route. A page whose [PagePopScope]
  /// refuses again sends its own `true` a frame later.
  void _onDrawerChanged(bool open) {
    _drawerOpen.value = open;
    _tellPlatform(canHandlePop: open);
  }

  /// The same `false` once the drawer is all the way shut, which the scaffold
  /// does not report.
  ///
  /// **A drag reports closing too early.** Past halfway the drawer reports
  /// itself closed while its entry is still on the route, so that `false` came
  /// back `true`; the entry goes on release, and the report it sends then is
  /// dropped by the scaffold as already said. The platform kept `true`, and
  /// back with nothing left to close finished the app. The drawer stops
  /// building its content once shut, so the content's `dispose` is the moment
  /// to ask again.
  ///
  /// **After the frame, not from `dispose` itself**, which runs with the tree
  /// locked: a listener that rebuilds on the answer would throw there. The
  /// route defers its own question for the same reason.
  ///
  /// Dragged all the way to the edge, the drawer leaves its entry on the route
  /// - the SDK's own doing, on any drawer - and the platform is told `true`,
  /// rightly: the next back is spent removing it.
  void _onDrawerGone() => WidgetsBinding.instance.addPostFrameCallback(
    (_) => _tellPlatform(canHandlePop: false),
  );

  void _tellPlatform({required bool canHandlePop}) {
    if (mounted) {
      NavigationNotification(canHandlePop: canHandlePop).dispatch(context);
    }
  }

  @override
  void dispose() {
    _drawerOpen.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FlipperRootScaffold(
      :child,
      :currentTab,
      :onTabSelected,
      :deviceLabel,
      :deviceStatus,
      :railGroups,
      :railExpanded,
      :onRailExpandedChanged,
      :railFooter,
    ) = widget;
    final colors = context.appColors;
    final groups = [
      FlipperRailGroup([_deviceRailItem(context)]),
      ...railGroups,
    ];
    // **In every layout, though only one can open it.** A `Scaffold` keeps
    // whether its drawer is open in its own state, and clears it on the
    // drawer's close report. A drawer dropped from the tree while open sends
    // that report from its `dispose`, after its key is unregistered, and the
    // `Scaffold` discards it - so the flag stayed set, and the next layout
    // that had a drawer drew it open by itself: open it, maximise the window,
    // restore it - or turn a phone held sideways upright and back. Kept here,
    // it stays open across the change instead, and closes the usual ways.
    //
    // Nothing else can open it: there is no edge to drag it out by, and the
    // pages' app bars sit in scaffolds of their own, so none of them grows a
    // button for it.
    final drawer = _RailDrawer(groups: groups, onGone: _onDrawerGone);
    final Widget scaffold;
    if (FlipperRootScaffold.isWide(context)) {
      final expandable = FlipperRootScaffold.canExpandRail(context);
      scaffold = Scaffold(
        backgroundColor: colors.background,
        drawer: drawer,
        drawerEnableOpenDragGesture: false,
        onDrawerChanged: _onDrawerChanged,
        body: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SideRail(
              expanded: expandable && railExpanded,
              toggle: expandable
                  ? _RailToggle(
                      tooltip: railExpanded
                          ? context.l10n.navMenuCollapse
                          : context.l10n.navMenuExpand,
                      expandedState: railExpanded,
                      onPressed: (_) => onRailExpandedChanged(!railExpanded),
                    )
                  : _RailToggle(
                      tooltip: MaterialLocalizations.of(context)
                          .openAppDrawerTooltip,
                      onPressed: (context) => Scaffold.of(context).openDrawer(),
                    ),
              groups: groups,
              footer: railFooter,
            ),
            Expanded(child: child),
          ],
        ),
      );
    } else {
      scaffold = Scaffold(
        backgroundColor: colors.background,
        drawer: drawer,
        drawerEnableOpenDragGesture: false,
        onDrawerChanged: _onDrawerChanged,
        body: child,
        bottomNavigationBar: Container(
          color: colors.card,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 8),
              child: Row(
                children: [
                  _BottomTabSlot(
                    icon: _DeviceNavIcon(status: deviceStatus),
                    label: context.l10n.navDevice,
                    announce: deviceLabel,
                    selected: currentTab == FlipperRootTab.device,
                    onTap: () => onTabSelected(FlipperRootTab.device),
                  ),
                  _BottomTabSlot(
                    icon: const _NavIcon(asset: 'assets/ic/app/files.svg'),
                    label: context.l10n.navArchive,
                    selected: currentTab == FlipperRootTab.archive,
                    onTap: () => onTabSelected(FlipperRootTab.archive),
                  ),
                  _BottomTabSlot(
                    icon: const _NavIcon(asset: 'assets/ic/app/apps.svg'),
                    label: context.l10n.navApps,
                    selected: currentTab == FlipperRootTab.apps,
                    onTap: () => onTabSelected(FlipperRootTab.apps),
                  ),
                  _BottomTabSlot(
                    icon: const _NavIcon(asset: 'assets/ic/appcat/tools.svg'),
                    label: context.l10n.navTools,
                    selected: currentTab == FlipperRootTab.tools,
                    onTap: () => onTabSelected(FlipperRootTab.tools),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return DrawerOverPage(open: _drawerOpen, child: scaffold);
  }

  /// The device destination, built here rather than handed in with the rest,
  /// because it draws the link state and the rest do not: the groups are
  /// built outside the shell's listener, and this follows the device. The
  /// bottom bar's device tab is built here for the same reason.
  FlipperRailItem _deviceRailItem(BuildContext context) {
    final FlipperRootScaffold(:currentTab, :deviceStatus, :deviceLabel) =
        widget;
    final colors = context.appColors;
    final selected = currentTab == FlipperRootTab.device;
    return FlipperRailItem(
      icon: _RailDeviceIcon(
        status: deviceStatus,
        color: selected ? colors.accent : colors.textMuted,
        // What is behind the dot, so its ring reads as a gap in the icon on
        // the selected pill as well as on the bare bar.
        ring: selected
            ? Color.alphaBlend(
                _selectedTint(colors.accent, colors),
                colors.card,
              )
            : colors.card,
      ),
      label: context.l10n.navDevice,
      detail: deviceLabel,
      color: colors.accent,
      selected: selected,
      onTap: () => widget.onTabSelected(FlipperRootTab.device),
    );
  }
}

/// The pill behind a selected destination.
Color _selectedTint(Color color, QAppColors colors) =>
    color.withValues(alpha: colors.isDark ? 0.20 : 0.14);

/// A side bar button's inset from the bar's edges, either side and above and
/// below.
const double _railButtonInset = 7;

/// The box a side bar button's icon is centred in.
const double _railIconWidth = 44;
const double _railIconHeight = 40;

/// What the side bar around a [FlipperRailButton] is doing: whether it shows
/// names, and, in the drawer, what to do before a destination's own tap.
///
/// Absent means no names and nothing before the tap, which is how a button
/// pumped on its own draws - and how every one of them drew before the bar
/// could show names.
class _RailScope extends InheritedWidget {
  const _RailScope({
    required this.expanded,
    this.beforeTap,
    required super.child,
  });

  final bool expanded;

  /// The drawer's close: choosing a destination there puts the drawer away
  /// and then goes. Here rather than in a copy of each item, so a field added
  /// to [FlipperRailItem] cannot be left out of the copy.
  final VoidCallback? beforeTap;

  static bool expandedOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_RailScope>()?.expanded ??
      false;

  /// Read at the tap, so it registers no dependency.
  static VoidCallback? beforeTapOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_RailScope>()?.beforeTap;

  @override
  bool updateShouldNotify(_RailScope oldWidget) =>
      oldWidget.expanded != expanded;
}

/// The side bar of a wide window: the toggle at the top, the destinations
/// under it, and the footer pinned at the foot.
class _SideRail extends StatelessWidget {
  const _SideRail({
    required this.expanded,
    required this.toggle,
    required this.groups,
    this.footer,
  });

  /// The bar's width inside its right border with the names folded away: a
  /// button's icon box and its inset either side. The border is outside this
  /// so the buttons get the whole of it: the bar used to be 58 *with* the
  /// border, and its 44-wide buttons were drawn in 43.
  static const double collapsedWidth = _railIconWidth + 2 * _railButtonInset;

  /// The same, with the names shown. The longest name in any of the nine
  /// languages is thirteen characters - "Інфрачервоний" - and takes about 105
  /// of the [_RailItemText.width] this leaves it.
  static const double expandedWidth = 220;

  final bool expanded;
  final Widget toggle;
  final List<FlipperRailGroup> groups;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final footer = this.footer;
    // A notch or a cutout on the left of a phone held sideways is the bar's
    // to clear, and it used to come out of the 58: the `SafeArea` below left
    // its buttons the rest. The inset is added to the width instead - and
    // outside the animated part of it, because a cutout is not the user's
    // doing: turned to put its cutout on the left, a phone's bar grew by the
    // inset over a fifth of a second while its buttons had lost it at once,
    // and were squeezed below their 44 for every frame of that.
    return ColoredBox(
      color: colors.card,
      child: Padding(
        padding: EdgeInsets.only(left: MediaQuery.paddingOf(context).left),
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          width: (expanded ? expandedWidth : collapsedWidth) + 1,
          clipBehavior: Clip.hardEdge,
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: colors.divider)),
          ),
          child: SafeArea(
            left: false,
            right: false,
            child: _RailScope(
              expanded: expanded,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 8),
                  // Above the scroll, so the way to the names is never
                  // scrolled out of reach.
                  toggle,
                  Expanded(child: _RailDestinations(groups: groups)),
                  // Its own layer: the update badge's ring repaints every
                  // frame while it spins, and nothing around it needs to.
                  if (footer != null) RepaintBoundary(child: footer),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The side bar's names over the page, for a wide window too narrow to give
/// them a column of their own. Choosing a destination closes it.
class _RailDrawer extends StatefulWidget {
  const _RailDrawer({required this.groups, required this.onGone});

  final List<FlipperRailGroup> groups;

  /// Called as the drawer, all the way shut, stops building this.
  final VoidCallback onGone;

  @override
  State<_RailDrawer> createState() => _RailDrawerState();
}

class _RailDrawerState extends State<_RailDrawer> {
  @override
  void dispose() {
    widget.onGone();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    void close() => Scaffold.of(context).closeDrawer();
    return Drawer(
      width: _SideRail.expandedWidth + MediaQuery.paddingOf(context).left,
      backgroundColor: colors.card,
      child: SafeArea(
        right: false,
        child: _RailScope(
          expanded: true,
          beforeTap: close,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 8),
              _RailToggle(
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                onPressed: (_) => close(),
              ),
              Expanded(child: _RailDestinations(groups: widget.groups)),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }
}

class _RailDestinations extends StatelessWidget {
  const _RailDestinations({required this.groups});

  final List<FlipperRailGroup> groups;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final expanded = _RailScope.expandedOf(context);
    // Scrolls when the destinations outgrow a short window, but a collapsed
    // bar is too narrow to give a scrollbar its own lane, and an expanded one
    // would draw it over the names.
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var g = 0; g < groups.length; g++) ...[
              if (expanded && groups[g].title != null)
                _RailHeading(title: groups[g].title!)
              else if (g > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  child: Divider(height: 1, color: colors.divider),
                ),
              for (final item in groups[g].items) FlipperRailButton(item: item),
            ],
          ],
        ),
      ),
    );
  }
}

/// A group's title over its destinations, in place of the divider.
class _RailHeading extends StatelessWidget {
  const _RailHeading({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 12, 4),
      child: _RailText(
        title,
        maxLines: 1,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: colors.textMuted,
        ),
      ),
    );
  }
}

/// The button at the top of the side bar, and the app's name beside it while
/// the names are shown.
///
/// What it does is the caller's: fold the names away or bring them back in a
/// window wide enough for them, open them over the page in one that is not,
/// and close them again from there.
class _RailToggle extends StatelessWidget {
  const _RailToggle({
    required this.tooltip,
    required this.onPressed,
    this.expandedState,
  });

  final String tooltip;

  /// Handed the button's own context, which is below the `Scaffold` whose
  /// drawer it may open.
  final void Function(BuildContext context) onPressed;

  /// Whether what it folds is open, for a screen reader; null where it opens
  /// or closes the drawer instead.
  final bool? expandedState;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final expanded = _RailScope.expandedOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: _railButtonInset,
        vertical: 3,
      ),
      child: Row(
        children: [
          Tooltip(
            message: tooltip,
            excludeFromSemantics: true,
            child: Semantics(
              container: true,
              button: true,
              expanded: expandedState,
              label: tooltip,
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(10),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onPressed(context),
                  child: SizedBox(
                    width: _railIconWidth,
                    height: _railIconHeight,
                    child: Icon(
                      Icons.menu_rounded,
                      size: 22,
                      color: colors.textMuted,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (expanded)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(left: 2, right: 10),
                child: _RailText(
                  context.l10n.appTitle,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One side bar button: a destination's, or, filled, the update badge's.
/// Public so a widget drawn in the bar's footer is the same size and shape as
/// the destinations above it, and shows its name the same way.
class FlipperRailButton extends StatelessWidget {
  const FlipperRailButton({super.key, required this.item});

  final FlipperRailItem item;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final expanded = _RailScope.expandedOf(context);
    final button = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: _railButtonInset,
        vertical: 3,
      ),
      child: Material(
        color: item.filled
            ? item.color
            : item.selected
            ? _selectedTint(item.color, colors)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            _RailScope.beforeTapOf(context)?.call();
            item.onTap();
          },
          // **A row with the names folded away too**, the icon at its start.
          // The bar is still at its expanded width on the first frame of the
          // fold, and an icon alone was stretched across it and centred - so
          // every icon jumped right and slid back while the bar narrowed.
          child: ExcludeSemantics(
            child: Row(
              children: [
                SizedBox(
                  width: _railIconWidth,
                  height: _railIconHeight,
                  child: Center(child: item.icon),
                ),
                if (expanded) Expanded(child: _RailItemText(item: item)),
              ],
            ),
          ),
        ),
      ),
    );
    // One node for a screen reader, the way Material's own buttons make it:
    // the label, with the button's tap and keyboard focus merged in. Not the
    // tooltip, which says the same, nor what the icon says - a progress
    // ring's percentage - which the label gives already, nor the text beside
    // it, which is the label.
    final node = Semantics(
      container: true,
      button: true,
      selected: item.filled ? null : item.selected,
      label: item.announcement,
      child: button,
    );
    // A tooltip only where the name is not on screen already.
    if (expanded) return node;
    return Tooltip(
      message: item.announcement,
      excludeFromSemantics: true,
      child: node,
    );
  }
}

/// A destination's name, and its detail under it, beside its icon.
///
/// **Laid out at the width the bar ends at, not the width it has.** The bar
/// animates its width when the names come and go, and a name laid out at each
/// frame's width would wrap and ellipsise its way through the animation -
/// a column of "…" for a fifth of a second, and a device row growing to four
/// lines and back. Laid out once at the end width and clipped, the text holds
/// still and the growing bar uncovers it.
class _RailItemText extends StatelessWidget {
  const _RailItemText({required this.item});

  final FlipperRailItem item;

  /// [_SideRail.expandedWidth] less a button's inset either side and its
  /// icon box. The text's own 2 and 10 either side are inside this.
  static const double width =
      _SideRail.expandedWidth - 2 * _railButtonInset - _railIconWidth;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final detail = item.detail;
    final Color nameColor;
    final Color detailColor;
    if (item.filled) {
      nameColor = colors.onAccent;
      detailColor = colors.onAccent;
    } else {
      nameColor = item.selected ? colors.textPrimary : colors.textSecondary;
      detailColor = colors.textMuted;
    }
    return ClipRect(
      child: OverflowBox(
        alignment: AlignmentDirectional.centerStart,
        minWidth: width,
        maxWidth: width,
        // As tall as the text, inside a scroll view that would otherwise give
        // it all the height there is.
        fit: OverflowBoxFit.deferToChild,
        child: Padding(
          padding: const EdgeInsets.only(left: 2, right: 10, top: 4, bottom: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _RailText(
                item.label,
                maxLines: 2,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: item.selected || item.filled
                      ? FontWeight.w700
                      : FontWeight.w500,
                  color: nameColor,
                ),
              ),
              // Two lines, not one: these are the eight link states, and #425
              // is what a cut costs them - "Syncing" and "Synced" share their
              // first nine to thirteen characters in seven of the nine
              // languages, and German's "Verbindung wird hergestellt" takes
              // more than one line of this column.
              if (detail != null)
                _RailText(
                  detail,
                  maxLines: 2,
                  style: TextStyle(fontSize: 12, color: detailColor),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Text in the side bar, which a screen replay may show.
///
/// Every string through here is chrome: a translated name, a group title, the
/// app's name, one of the eight link states, which are translated constants
/// too, or the update badge's status - a translated sentence around a
/// qUnleashed release version from the update feed, or a download percentage.
/// Not the Flipper's own name, which the device page shows and this bar does
/// not. ADR 0013 §6.4.
class _RailText extends StatelessWidget with VisibleSurface {
  const _RailText(this.text, {required this.maxLines, required this.style});

  final String text;
  final int maxLines;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      maxLines: maxLines,
      overflow: maxLines == 1 ? TextOverflow.fade : TextOverflow.ellipsis,
      softWrap: maxLines > 1,
      style: style,
    );
  }
}

/// Rail icon drawn from an SVG asset in a single flat [color].
class FlipperRailIcon extends StatelessWidget {
  const FlipperRailIcon({
    super.key,
    required this.asset,
    required this.color,
    this.size = 22,
  });

  final String asset;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return QSvg(asset, width: size, height: size, color: color);
  }
}

/// One quarter of the bottom bar. The tabs are given equal slots rather than
/// their natural widths: the device tab's label is a connection state, and a
/// long one - German's "Verbindung wird hergestellt" - used to push the bar
/// past the edge of the screen.
class _BottomTabSlot extends StatelessWidget {
  const _BottomTabSlot({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.announce,
  });

  final Widget icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// Said after [label] instead of [label] alone, for a tab whose icon
  /// carries something the label does not. Only the device tab does.
  final String? announce;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: _BottomTab(
        icon: icon,
        label: label,
        announce: announce,
        selected: selected,
        onTap: onTap,
      ),
    );
  }
}

/// [child] announced as "[label], [announcement]" rather than as [label].
///
/// The dot on the device tab's icon is the only thing in the bar that carries
/// meaning no label spells, so it is the only tab that passes an
/// announcement. [ExcludeSemantics] because the label is inside [child] and
/// would otherwise be read twice.
Widget _announced(String? announcement, String label, Widget child) {
  if (announcement == null) return child;
  return Semantics(
    container: true,
    label: '$label, $announcement',
    child: ExcludeSemantics(child: child),
  );
}

class _BottomTab extends StatelessWidget with VisibleSurface {
  const _BottomTab({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.announce,
  });

  final Widget icon;
  final String label;
  final String? announce;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final color = selected ? colors.textPrimary : colors.textMuted;
    final announcement = announce;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: _announced(
            announcement,
            label,
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(width: 42, height: 24, child: icon),
                const SizedBox(height: 4),
                TabLabel(label: label, color: color),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A bottom-bar label, drawn at the size the bar is designed at where it
/// fits, and as near to it as the slot allows where it does not.
///
/// Public for `test/nav_bar_label_fit_test.dart` alone, which is where the
/// contract below is pinned. It was private while the device tab's label was
/// a *status*, because that made every tab's label an arbitrary string the
/// bar's own API accepted and so gave the fit cases a vehicle. #429 made that
/// label a noun from the ARB like the other three, and with it the bar has no
/// way left to be handed a long label - which is the point of #429 and would
/// have left the fit untestable. Exposing the label is the smaller price, and
/// the better test: the contract is this widget's, not the shell's.
///
/// A slot is a quarter of the bar less the 16 of padding around the label: 74
/// on a 360 dp phone with no cutout, 64 on a 320. Cut at a fixed size in that
/// box, the device states stop telling each other apart. `deviceStateSyncing`
/// and `deviceStateSynced` share nine to thirteen leading characters in seven
/// of the nine locales, so an ellipsis that eats the tail leaves the same
/// word on screen for "a sync is running" and "the sync has finished" and the
/// bar reads as if nothing happened; `deviceStateConnecting` and
/// `deviceStateConnected` share six to eight in five, English included.
/// #425
///
/// **Measured off Roboto Bold's own advance widths** plus the quarter of
/// letter spacing Material charges per glyph, and **nothing in this
/// repository re-derives the numbers below** - the test font cannot stand in
/// for either, since every glyph of that one is a square of the font size,
/// about twice a real one. They are reproduced in the PR for #425; what the
/// suite holds is the weaker claim that survives any font, which
/// `test/nav_bar_label_fit_test.dart` states.
///
/// At 10 dp "Синхронизирован" is 88.2 and "Синхронизация" 76.7, so that pair
/// collides in three locales on a 320 dp phone at the default font size -
/// Russian, Belarusian and German - and the scaler takes the rest: at 360 dp
/// none at 1.0, three at 1.15, six at the 1.3 Android calls "large", all eight
/// by 2.5. Over the eight states, their 28 pairs, four phone widths and seven
/// scalers, 20 pairs collided somewhere. Measured again with the fit in place:
/// none does.
///
/// ## The floor is a trade, and it is this label's, not the user's
///
/// The label shrinks no further than [_minFontSize], and under that it is cut
/// after all. German's `deviceStateConnecting` ("Verbindung wird hergestellt")
/// is 131.4 dp and fits no phone at any size worth reading, which is why the
/// slots are equal in the first place - see [_BottomTabSlot]. At the floor it
/// shows 16 of its 27 characters on a 360 dp phone where the clip showed 12,
/// and it is the only state in any locale that is cut at all above the 320 dp
/// end, so there is nothing for it to be read as. That last part is a property
/// of the eight translations rather than of this widget, which is why the
/// per-locale group in the test file checks it rather than this doc claiming
/// it.
///
/// The cost is that **a raised text-size setting buys this one label almost
/// nothing**: it is already as large as the slot allows, so what the setting
/// raises is the size it is measured against, not the size it is drawn at.
/// That is the trade #425 chose - "let the text be as small as it must be
/// rather than clipped" - and it is the right way round only because the
/// alternative is a word that cannot be told from another word. The layout
/// that would honour both is a different change: a named device tab with the
/// state on its icon, or a second line above some scaler. #429.
///
/// ## No arithmetic in the fit
///
/// `FittedBox` lays its child out unconstrained and scales it down into the
/// slot, which is the fit. `scaleDown` never scales *up*, which is the cap at
/// the asked size - and so is the reserved line, since a box one line of
/// [asked] tall leaves a label with width to spare no height to grow into
/// either; the two say the same thing and the mutation note in the test file
/// records that neither alone is observable. The cap on the child's own width
/// is the floor, because a child at most `asked / floor` times the slot cannot
/// be scaled by less than `floor / asked`. Past that the paragraph ellipsises
/// at the asked size, which leaves the same glyphs on screen as laying it out
/// at the floor would.
///
/// An earlier draft of this did the same thing by measuring the label with two
/// `TextPainter` probes and solving for the size that fits. It worked, and
/// every defect it could have had was in the model rather than the layout:
/// letter spacing is charged per glyph and does not scale with the size, so
/// one probe gives a ratio that is wide by exactly that; `Text` merges
/// `FontWeight.bold` over its style under the system bold-text setting, so the
/// probe had to say `w700` and not `bold`; a `MediaQuery` letter- or
/// word-spacing override is applied to the span rather than the style, so the
/// probe could not see it at all; and a platform that rounds advances to whole
/// pixels breaks the linearity the two probes assume. A `FittedBox` measures
/// the paragraph the tree actually laid out, so none of those is reachable.
@visibleForTesting
class TabLabel extends StatelessWidget {
  const TabLabel({required this.label, required this.color});

  final String label;
  final Color color;

  /// The size the bar is designed at, and the most that will be drawn.
  static const double _fontSize = 10;

  /// The least that will be drawn. A state nobody can read is no better than
  /// a state nobody can tell apart, so the shrinking stops here and the
  /// ellipsis comes back.
  static const double _minFontSize = 8;

  @override
  Widget build(BuildContext context) {
    final asked = MediaQuery.textScalerOf(context).scale(_fontSize);
    // A scaler below the floor is the one case where the floor is not one:
    // a size nobody asked for is not an improvement on a cut.
    final floor = math.min(_minFontSize, asked);
    // The style the `Text` below will draw with, rather than the one passed
    // to it: `Material` puts `textTheme.bodyMedium` in front of its child as
    // the `DefaultTextStyle`, and that is where the line height the box is
    // reserved at comes from. Merged here so that the two cannot disagree -
    // `bodyMedium` is `inherit: false` and `merge` keeps that, so the `Text`
    // takes this verbatim.
    final style = DefaultTextStyle.of(context).style.merge(
      TextStyle(fontSize: asked, fontWeight: FontWeight.w700, color: color),
    );
    final probe = TextPainter(
      text: TextSpan(text: label, style: style),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: TextScaler.noScaling,
    )..layout();
    final line = probe.height;
    probe.dispose();
    // The height [asked] would have taken, so the row of icons stays level and
    // stays put while a shrinking label changes under it. It is also what
    // keeps `scaleDown` off the height: `RenderFittedBox` sizes itself by
    // `constrainSizeAndAttemptToPreserveAspectRatio`, so with a tight box the
    // fitted label is centred in a line of the full height instead of
    // dragging the line down with it.
    return SizedBox(
      height: line,
      child: LayoutBuilder(
        builder: (context, constraints) => FittedBox(
          fit: BoxFit.scaleDown,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: constraints.maxWidth * asked / floor,
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              // The scaler is already in [asked], and in the size this is
              // scaled down from; applying it again would square it.
              textScaler: TextScaler.noScaling,
              style: style,
            ),
          ),
        ),
      ),
    );
  }
}

/// The dot [_StatusDot] draws, so a test can read its colour.
///
/// A key rather than a semantics value: what the dot says is already
/// announced with the tab's label - `_announced` in the bottom bar,
/// [FlipperRailItem.announcement] in the side bar - and a second
/// announcement for the same fact would be read out twice.
@visibleForTesting
const Key deviceStatusDotKey = ValueKey('deviceStatusDot');

/// The link state as a dot, in a ring of [ring] - the colour behind it, so
/// the dot reads as separate from the icon's own strokes rather than as part
/// of the drawing.
class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.status, required this.ring});

  final DeviceTabStatus status;
  final Color ring;

  /// The dot's diameter, and the ring around it.
  static const double _dot = 8;
  static const double _ring = 2;

  static const double size = _dot + _ring * 2;

  Color _color(QAppColors colors) => switch (status) {
    DeviceTabStatus.absent => colors.textMuted,
    DeviceTabStatus.working => colors.info,
    DeviceTabStatus.ready => colors.success,
    DeviceTabStatus.attention => colors.danger,
  };

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: ring, shape: BoxShape.circle),
      child: Center(
        child: Container(
          key: deviceStatusDotKey,
          width: _dot,
          height: _dot,
          decoration: BoxDecoration(
            color: _color(context.appColors),
            shape: BoxShape.circle,
          ),
        ),
      ),
    );
  }
}

/// The device tab's icon with the link state as a dot on its corner.
///
/// Drawn in the icon's own 42x24 box rather than beside it, so the state
/// costs no width at any text size - which is the whole point of #429.
class _DeviceNavIcon extends StatelessWidget {
  const _DeviceNavIcon({required this.status});

  final DeviceTabStatus status;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        const Positioned.fill(
          child: _NavIcon(asset: 'assets/ic/device/flipper.svg'),
        ),
        Positioned(
          right: 0,
          top: 0,
          child: _StatusDot(status: status, ring: context.appColors.card),
        ),
      ],
    );
  }
}

/// The side bar's device icon, with the same dot as the bottom bar's on its
/// corner.
///
/// The side bar never showed the link state at all until it could show
/// names, so a wide window said whether a Flipper was connected only on the
/// device page. The dot is drawn in both widths of the bar; the state's words
/// are the destination's detail line when the names are shown.
class _RailDeviceIcon extends StatelessWidget {
  const _RailDeviceIcon({
    required this.status,
    required this.color,
    required this.ring,
  });

  final DeviceTabStatus status;
  final Color color;
  final Color ring;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 22,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          FlipperRailIcon(asset: 'assets/ic/device/flipper.svg', color: color),
          // Over the icon's top corner, half out of its box: the 44x40
          // button around it has the room.
          Positioned(
            right: -_StatusDot.size / 2,
            top: -_StatusDot.size / 2,
            child: _StatusDot(status: status, ring: ring),
          ),
        ],
      ),
    );
  }
}

class _NavIcon extends StatelessWidget {
  const _NavIcon({required this.asset});

  final String asset;

  @override
  Widget build(BuildContext context) {
    return QSvg(asset, color: context.appColors.textMuted);
  }
}
