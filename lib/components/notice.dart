import 'package:flutter/material.dart';

import '../theme/theme.dart';

/// The notice surface: a 12 % fill, a 40 % border and radius 8, at padding 12.
///
/// `_StrandedNotice`'s anatomy, which was the first of these in the codebase,
/// and the shape new code kept arriving at — the permission notice's body, the
/// permission gate's hint box, and now the one that says where the app's
/// folder went (#514). It lived in `permission_notice.dart` while both of
/// those were about a permission; the third is not, and a storage notice
/// reaching into a file named after permissions to borrow its fill opacity is
/// how two copies of these figures get made.
///
/// `_StrandedNotice` still builds its own `Container`, so these figures are
/// still a second copy rather than a shared one. Rebuilding that on this is the
/// follow-up, unchanged by the move.
Widget noticeBox({required Color tone, required Widget child}) {
  return Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: tone.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: tone.withValues(alpha: 0.4)),
    ),
    child: child,
  );
}

/// A notice: a glyph, a heading, a sentence, and whatever the caller offers.
///
/// What the permission notice and the storage-root notice have in common, and
/// nothing else. It knows no permission and no storage: it draws, and the
/// decision about *whether* to draw belongs to the caller, because the two have
/// nothing in common there — one asks a `PermissionCenter`, the other asks
/// which folder resolved.
///
/// Two named action slots and not a `List<Widget>`, which is what this took
/// first. The code it replaced built that list locally and could not violate
/// the rule — `PermissionNotice._actions` was `[if (action != null) …, if
/// (canDismiss) …]`, so at most one of each in a fixed order, by
/// construction. A list admits three primaries, a dismiss before a primary,
/// or an `ElevatedButton` matching nothing in the design, with "use
/// [noticeAction] and [noticeDismiss]" as the only thing holding the line —
/// a sentence, which is the anti-pattern CLAUDE.md names. Both call sites
/// already have exactly this shape, so the narrower type costs them nothing
/// and the extraction stops widening the contract it was meant to protect.
class NoticeCard extends StatelessWidget {
  const NoticeCard({
    super.key,
    required this.tone,
    required this.icon,
    required this.title,
    required this.body,
    this.action,
    this.dismiss,
  });

  /// The meaning colour: the fill, the border and the glyph.
  final Color tone;

  /// Always drawn. Every meaning colour carries a glyph as well, because
  /// `success` and `danger` are not reliably distinguishable by hue alone and
  /// two of the three permission severities are reds.
  final IconData icon;

  /// What is out of reach, in the user's terms. One line.
  final String title;

  /// What still works, and how to fix it. The sentence that stops a failure
  /// reading as a broken app.
  final String body;

  /// The primary button, from [noticeAction]. Omitted where the surface has
  /// nothing to offer.
  final Widget? action;

  /// The quiet second button, from [noticeDismiss]. Drawn after [action],
  /// always, which is the order a list could not promise.
  final Widget? dismiss;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return noticeBox(
      tone: tone,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 18, color: tone),
              const SizedBox(width: 10),
              Expanded(child: _text(colors)),
            ],
          ),
          if (action != null || dismiss != null) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 8, runSpacing: 4, children: [?action, ?dismiss]),
          ],
        ],
      ),
    );
  }

  Widget _text(QAppColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 13,
            height: 1.2,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 4),
        // Selectable, like `_StrandedNotice`'s body was: these sentences name
        // a folder or a settings path the user may want to copy.
        SelectableText(
          body,
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 13,
            height: 1.35,
          ),
        ),
      ],
    );
  }
}

/// The primary button on a notice: outlined in the meaning colour.
Widget noticeAction({
  required BuildContext context,
  required Color tone,
  required String label,
  required VoidCallback? onPressed,
}) {
  final colors = context.appColors;
  return OutlinedButton(
    onPressed: onPressed,
    style: OutlinedButton.styleFrom(
      foregroundColor: colors.textPrimary,
      side: BorderSide(color: tone),
      shape: const StadiumBorder(),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      visualDensity: VisualDensity.compact,
    ),
    child: Text(
      label,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    ),
  );
}

/// The quiet second button: put the notice away, or decline the offer.
Widget noticeDismiss({
  required BuildContext context,
  required String label,
  required VoidCallback onPressed,
}) {
  final colors = context.appColors;
  return TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: colors.textSecondary,
      shape: const StadiumBorder(),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      visualDensity: VisualDensity.compact,
    ),
    child: Text(
      label,
      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
    ),
  );
}
