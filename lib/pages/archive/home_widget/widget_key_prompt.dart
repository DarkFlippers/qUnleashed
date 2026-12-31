import 'package:flutter/material.dart';

import '../../../components/archive/category.dart';
import '../../../components/archive/ir_buttons.dart';
import '../../../components/archive/models/key.dart';
import '../../../components/archive/parser.dart';
import '../../../components/archive/subghz_protocols.dart';
import '../../../components/notification.dart';
import '../../../services/home_widget/widget_key.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';
import '../overview/controller.dart';
import '../overview/failure_toast.dart';
import '../overview/key_bytes.dart';
import 'ir_button_page.dart';

/// What a widget needs to send [key], with everything only the user can say:
/// which button of a remote, and that a rolling code may be moved by a tap.
///
/// Null when the user backed out, or when [key] could not be read or turned out
/// to be nothing a widget can send, which they are told here.
Future<WidgetKey?> askForWidgetKey(
  BuildContext context,
  ArchiveController controller,
  ArchiveKey key,
) async {
  switch (key.category) {
    case ArchiveCategory.infrared:
      final bytes = await _read(context, controller, key);
      if (bytes == null || !context.mounted) return null;
      final buttons = parseIrButtons(bytes);
      if (buttons.isEmpty) {
        _refuse(context, context.l10n.homeWidgetNoButtons);
        return null;
      }
      final button = await Navigator.of(context).push<IrButton>(
        MaterialPageRoute(builder: (_) => IrButtonPage(buttons: buttons)),
      );
      if (button == null) return null;
      return WidgetKey.fromArchiveKey(key, button: button);

    case ArchiveCategory.subghz || ArchiveCategory.wardriving:
      var protocol = key.protocol;
      if (protocol == null) {
        final bytes = await _read(context, controller, key);
        if (bytes == null || !context.mounted) return null;
        protocol = parseArchiveKeyMetaContent(
          key.category,
          String.fromCharCodes(bytes),
        ).protocol;
      }
      if (protocol == null || isReceiveOnly(protocol)) {
        _refuse(context, context.l10n.homeWidgetCannotSend);
        return null;
      }
      if (isRollingCode(protocol) &&
          !await _acceptsRollingCode(context, protocol)) {
        return null;
      }
      return WidgetKey.fromArchiveKey(key);

    case ArchiveCategory.nfc ||
        ArchiveCategory.rfid ||
        ArchiveCategory.ibutton ||
        ArchiveCategory.badusb ||
        ArchiveCategory.javascript:
      return WidgetKey.fromArchiveKey(key);
  }
}

Future<List<int>?> _read(
  BuildContext context,
  ArchiveController controller,
  ArchiveKey key,
) async {
  final (:bytes, :reason) = await readKeyCopy(controller, key);
  if (bytes == null && context.mounted) {
    _refuse(
      context,
      withArchiveReason(
        context,
        context.l10n.archiveCouldNotRead(key.fileName),
        reason,
      ),
    );
  }
  return bytes;
}

void _refuse(BuildContext context, String message) =>
    context.showNotification(message, type: QNotificationType.error);

Future<bool> _acceptsRollingCode(BuildContext context, String protocol) async {
  final colors = context.appColors;
  final accepted = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: colors.dialogBackground,
      title: Text(
        ctx.l10n.homeWidgetRollingTitle,
        style: TextStyle(color: colors.dialogText),
      ),
      content: Text(
        ctx.l10n.homeWidgetRollingBody(protocol),
        style: TextStyle(color: colors.dialogMuted, height: 1.4),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(ctx.l10n.commonCancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(ctx.l10n.homeWidgetRollingAdd),
        ),
      ],
    ),
  );
  return accepted ?? false;
}
