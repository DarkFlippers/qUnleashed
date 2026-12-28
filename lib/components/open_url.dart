import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/localization/l10n.dart';
import '../services/logging.dart';
import '../theme/theme.dart';

/// The project's privacy policy. Linked from the window that asks about
/// reports and from the About page: Google Play wants it reachable from inside
/// the app.
const String kPrivacyPolicyUrl =
    'https://qunleashed.app/legal/privacy-policy.html';

Future<void> openUrl(
  BuildContext context,
  String url, {
  bool inApp = true,
}) async {
  if (url.isEmpty) return;
  final uri = Uri.tryParse(url);
  if (uri == null) return;

  if (!_inAppSupported) {
    await openExternally(uri);
    return;
  }

  if (inApp) {
    await _launchInApp(uri);
    return;
  }

  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    barrierColor: Colors.black54,
    builder: (ctx) => _OpenUrlMenu(uri: uri),
  );
}

bool get _inAppSupported {
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
    case TargetPlatform.iOS:
      return true;
    default:
      return false;
  }
}

Future<void> _launchInApp(Uri uri) async {
  try {
    final ok = await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
    if (!ok) await openExternally(uri);
  } catch (_) {
    await openExternally(uri);
  }
}

/// Opens [uri] in whatever the system has for it, without asking where. A link
/// nothing opens is logged; it does not throw.
Future<void> openExternally(Uri uri) async {
  try {
    // False rather than a throw is how some platforms say nothing opened the
    // link: Windows when no program is registered for its scheme, macOS and
    // iOS when the system turns it down. The tap did nothing, as below.
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      LogService.warn('[OpenUrl] no application opened $uri');
    }
  } catch (e) {
    // The end of the line: the in-app view has already fallen through to
    // here, so there is nothing left to try and nothing on screen changes.
    // The user taps a link and the app does nothing at all.
    LogService.warn('[OpenUrl] could not open $uri: $e');
  }
}

class _OpenUrlMenu extends StatelessWidget {
  const _OpenUrlMenu({required this.uri});

  final Uri uri;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Dialog(
      backgroundColor: colors.card,
      insetPadding: const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Text(
              uri.toString(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
          ),
          ListTile(
            leading: Icon(Icons.open_in_new, color: colors.textPrimary),
            title: Text(
              context.l10n.openInApp,
              style: TextStyle(color: colors.textPrimary),
            ),
            onTap: () {
              Navigator.of(context).pop();
              _launchInApp(uri);
            },
          ),
          ListTile(
            leading: Icon(Icons.public, color: colors.textPrimary),
            title: Text(
              context.l10n.openInBrowser,
              style: TextStyle(color: colors.textPrimary),
            ),
            onTap: () {
              Navigator.of(context).pop();
              openExternally(uri);
            },
          ),
          const SizedBox(height: 6),
        ],
      ),
    );
  }
}
