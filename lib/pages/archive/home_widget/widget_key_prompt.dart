import 'package:flutter/widgets.dart';

import '../../../components/archive/category.dart';
import '../../../components/archive/ir_buttons.dart';
import '../../../components/archive/models/key.dart';
import '../../../components/archive/parser.dart';
import '../../../components/archive/subghz_protocols.dart';
import '../../../components/dialogs/confirm.dart';
import '../../../components/navigation.dart';
import '../../../components/notification.dart';
import '../../../services/home_widget/widget_key.dart';
import '../../../services/localization/l10n.dart';
import '../overview/controller.dart';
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
      final bytes = await readKeyOrSay(context, controller, key);
      if (bytes == null || !context.mounted) return null;
      final buttons = parseIrButtons(bytes);
      if (buttons.isEmpty) {
        _refuse(context, context.l10n.homeWidgetNoButtons);
        return null;
      }
      final button = await pushPage<IrButton>(
        context,
        (_) => IrButtonPage(buttons: buttons),
      );
      if (button == null) return null;
      return WidgetKey.fromArchiveKey(key, button: button);

    case ArchiveCategory.subghz || ArchiveCategory.wardriving:
      var protocol = key.protocol;
      if (protocol == null) {
        final bytes = await readKeyOrSay(context, controller, key);
        if (bytes == null || !context.mounted) return null;
        protocol = parseArchiveKeyMetaContent(
          key.category,
          String.fromCharCodes(bytes),
        ).protocol;
      }
      if (protocol == null ||
          !WidgetKey.canSend(key.copyWith(protocol: protocol))) {
        _refuse(context, context.l10n.homeWidgetCannotSend);
        return null;
      }
      if (isRollingCode(protocol) &&
          !await QConfirmDialog.show(
            context,
            title: context.l10n.homeWidgetRollingTitle,
            message: context.l10n.homeWidgetRollingBody(protocol),
            confirmLabel: context.l10n.homeWidgetRollingAdd,
            destructive: false,
          )) {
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

void _refuse(BuildContext context, String message) =>
    context.showNotification(message, type: QNotificationType.error);
