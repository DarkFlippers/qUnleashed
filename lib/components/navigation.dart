import 'dart:typed_data';

import 'package:flipperlib/flipperlib.dart';
import 'package:flutter/material.dart';

import '../services/incoming_file/service.dart';
import 'archive/category.dart';

/// Screens one feature opens in another. The pages themselves are registered by
/// `app/routes.dart`, so a feature never has to import a sibling feature.
enum AppRoute {
  remoteControl,
  pixelEditor,
  plotter,
  archiveMap,
  fliblerProject,
  appSettings,
  mapSettings,
  about,
  assemblerConsole,
  assemblerSettings,
  keyDictionary,
  incomingFile,
  installApp,
}

/// Arguments for [AppRoute.keyDictionary]: the user or the system file of a
/// key dictionary - see `isKeyDictFile` - opened in the Key Dictionaries
/// tool.
class KeyDictionaryArgs {
  const KeyDictionaryArgs({required this.remotePath, required this.client});

  final String remotePath;

  /// The Flipper the file is on. ADR 0002.
  final FlipperClient client;
}

/// Arguments for [AppRoute.incomingFile]: a file from outside this app, open in
/// the editor.
class IncomingFileArgs {
  const IncomingFileArgs({
    required this.file,
    required this.name,
    required this.category,
    required this.client,
  });

  final OpenableFile file;

  /// What the file is called on the Flipper, which need not be what
  /// [OpenableFile.name] says.
  final String name;
  final ArchiveCategory category;

  /// The Flipper it can be uploaded to. ADR 0002.
  final FlipperClient client;
}

/// Arguments for [AppRoute.installApp]: a `.fap` that is not from a catalog.
class InstallAppArgs {
  const InstallAppArgs({required this.fileName, required this.bytes});

  final String fileName;
  final Uint8List bytes;
}

/// Arguments for [AppRoute.pixelEditor]: one image file on the Flipper.
class PixelEditorArgs {
  const PixelEditorArgs({required this.remotePath, required this.client});

  final String remotePath;

  /// The Flipper the drawing is read from and written back to. Required
  /// rather than defaulted, so an editor opened from one device cannot save
  /// to another. ADR 0002.
  final FlipperClient client;
}

/// Arguments for [AppRoute.plotter]: a captured signal to plot right away.
class PlotterArgs {
  const PlotterArgs({required this.bytes, required this.name});

  final Uint8List bytes;
  final String name;
}

typedef AppRouteBuilder = Widget Function(BuildContext context, Object? args);

final Map<AppRoute, AppRouteBuilder> _builders = {};

void registerRoute(AppRoute route, AppRouteBuilder builder) {
  _builders[route] = builder;
}

/// Pushes [route] onto the navigator. Throws when nobody registered it, which
/// can only happen if `app/routes.dart` was not run at startup.
///
/// With [replace] it takes the place of [context]'s own page, also when another
/// page is above that one by now, and then stays under it. Once [context]'s
/// page is closed, nothing is opened and the answer is null at once.
///
/// The route is **named**, after the enum. That is the one thing a navigator
/// observer needs in order to say which screen a transaction belongs to, and
/// ADR 0013 puts the names here rather than at the push sites: the 25
/// `MaterialPageRoute`s inside features stay unnamed, because naming them
/// would be 24 strings to keep in step with nothing enforcing it, where this
/// is derived from the enum and cannot drift. (24, not the 25 this said:
/// replacing the Log screen with Diagnostics moved it.)
Future<T?> openRoute<T>(
  BuildContext context,
  AppRoute route, {
  Object? args,
  bool replace = false,
}) {
  final builder = _builders[route];
  if (builder == null) {
    throw StateError('Route $route is not registered');
  }
  final page = MaterialPageRoute<T>(
    builder: (ctx) => builder(ctx, args),
    settings: RouteSettings(name: route.name),
  );
  final navigator = Navigator.of(context);
  if (!replace) return navigator.push(page);
  final own = ModalRoute.of(context);
  if (own == null || !own.isActive) return Future<T?>.value();
  if (own.isCurrent) return navigator.pushReplacement(page);
  navigator.replace(oldRoute: own, newRoute: page);
  return page.popped;
}

/// Whether [context]'s page is still the top of the navigator.
///
/// The guard for a handler whose whole effect is a synchronous push. A second
/// tap on the card that pushed a page stacks an identical copy of it, and both
/// have to be dismissed separately; where the pushed page fetches in
/// `initState`, it also fetches twice. `Route.isCurrent` goes false for the
/// pusher as soon as the pushed entry is present, which happens synchronously
/// with the push, so the second tap answers no.
///
/// A flag set in the handler cannot do this job here, because there is no await
/// to hold it across: it would have to be cleared when the pushed route
/// returns, which means keeping state for a question the navigator already
/// answers.
///
/// How reachable the second tap is depends on the platform and on where the
/// control sits. This app overrides no `pageTransitionsTheme`, so the
/// transition is the framework default per platform, and what decides whether
/// the click lands on the control or on the page arriving over it is coverage
/// under hit-testing. The guard does not depend on any of that, which is why
/// it is applied everywhere rather than behind a platform check. #244.
///
/// It costs no legitimate tap after a pop, which a draft of this comment
/// claimed it did: `pop()` flushes the history synchronously and leaves the
/// popped entry past `remove`, so the page below is current again the instant
/// the pop is requested rather than when the exit animation finalizes -
/// measured against the pinned SDK, not reasoned. That also settles the
/// comparison with a flag cleared on the pushed route's future, which would
/// clear at the same instant and needs a field, a `setState` and
/// dispose-safety.
///
/// What it does refuse is a push from a page with *anything* above it, a
/// dialog or a bottom sheet included. For a handler whose whole body is a
/// push, that is right. It is why this is not folded into [openRoute], whose
/// callers include two that push from a page while a sheet or dialog of their
/// own is still being dismissed.
///
/// [ModalRoute.isCurrentOf] rather than `ModalRoute.of(context)?.isCurrent`:
/// the aspect-scoped accessor depends on that one field, where the plain `of`
/// registers a dependency on the whole route scope and rebuilds the caller
/// when any of five unrelated properties changes.
///
/// True when there is no [ModalRoute] - a widget pumped outside one, which is
/// most widget tests. Refusing to push when the question cannot be answered
/// would break navigation to stop a duplicate of it.
bool isTopRoute(BuildContext context) =>
    ModalRoute.isCurrentOf(context) ?? true;

/// The route on top of [navigator].
Route<dynamic> topRoute(NavigatorState navigator) {
  late Route<dynamic> top;
  // Closes nothing: the first route it is given is the one on top.
  navigator.popUntil((route) {
    top = route;
    return true;
  });
  return top;
}

/// Whether another page is above [context]'s, also when that page has a dialog
/// of its own open. False when everything above is a sheet, menu or dialog of
/// [context]'s own page.
///
/// The navigator does not list its routes, so this goes by two signs: the route
/// on top is a page, or a page that covers this one has stopped its tickers. A
/// page that opens a dialog while it still slides in shows neither, and is
/// missed.
bool isUnderPage(BuildContext context) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive || route.isCurrent) return false;
  return topRoute(Navigator.of(context)) is PageRoute ||
      !TickerMode.getValuesNotifier(context).value.enabled;
}

/// Closes every route above [route], so that it is on top. That includes pages,
/// so ask [isUnderPage] first where one could be up that is not the caller's.
/// False, closing nothing, once [route] is no longer active - on its way out or
/// gone - for `popUntil` looking for a route that is not there closes every
/// route under it, the app's first page included.
bool closeAbove(NavigatorState navigator, Route<dynamic> route) {
  if (!route.isActive) return false;
  navigator.popUntil((r) => r == route);
  return true;
}

/// Closes [context]'s own page or dialog, and nothing else. Does nothing once it
/// is closed, but [context] must still be mounted.
///
/// For one that closes itself after waiting for something. A `pop` closes what
/// is on top, and by then that can be a file from another app.
void closeOwnRoute(BuildContext context) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  final navigator = Navigator.of(context);
  if (route.isCurrent) {
    navigator.pop();
  } else {
    navigator.removeRoute(route);
  }
}

/// Pushes a page built by [builder], unless something is already above
/// [context]'s page.
///
/// The guarded form of `Navigator.of(context).push(MaterialPageRoute(...))`,
/// and what a tap handler whose whole effect is a push should call. The check
/// and the push are worth nothing apart, and nine sites held them adjacent by
/// hand before this existed - three others in the same files did not, which is
/// how #244 stayed open at them.
///
/// Unnamed, like the two dozen `MaterialPageRoute`s inside features: ADR 0013
/// puts route names on the ones [openRoute] owns, derived from the enum, and
/// naming these would be strings to keep in step with nothing enforcing it.
///
/// Answers null without pushing when it refuses, which a caller reading the
/// pop's result cannot tell from a page dismissed with nothing - correctly, as
/// in both cases nothing came back.
Future<T?> pushPage<T>(BuildContext context, WidgetBuilder builder) {
  if (!isTopRoute(context)) return Future<T?>.value();
  return Navigator.of(context).push<T>(MaterialPageRoute<T>(builder: builder));
}
