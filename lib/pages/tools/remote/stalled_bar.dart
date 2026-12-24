import 'package:flutter/material.dart';

import '../../../services/connection/link_service.dart';
import '../../../services/localization/l10n.dart';

/// Says that the app has stopped trying to take a held CLI back, and offers
/// another try. For the two pages that hold one: the terminal and the device
/// logs.
///
/// A bar and not a line among the output, because it is true until something
/// changes, and the button that changes it belongs beside it.
/// [LinkService.cliStalled] says when, and it goes by itself. Not a toast, for
/// the reason `AutoConnectHintCard` gives. #467.
class CliStalledBar extends StatelessWidget {
  const CliStalledBar({
    super.key,
    required this.links,
    required this.background,
    required this.foreground,
    required this.action,
  });

  final LinkService links;

  /// The page's own colours: the terminal is dark whatever the theme is.
  final Color background;
  final Color foreground;
  final Color action;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: links,
      builder: (context, _) {
        if (!links.cliStalled) return const SizedBox.shrink();
        return Material(
          color: background,
          child: SafeArea(
            top: false,
            bottom: false,
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 8, 4),
              child: Row(
                children: [
                  Icon(Icons.link_off, size: 18, color: foreground),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      context.l10n.cliStalled,
                      style: TextStyle(color: foreground, fontSize: 13),
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: links.retryCli,
                    style: TextButton.styleFrom(foregroundColor: action),
                    child: Text(context.l10n.commonRetry),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
