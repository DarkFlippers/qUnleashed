import 'package:flipperlib/flipperlib.dart' show FlipperLink;
import 'package:flutter/material.dart';

import '../../../services/connection/device_settings.dart';
import '../../../services/connection/link_service.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';

/// Asked before a firmware goes over Bluetooth, which is several times slower
/// than a cable: of the installs that uploaded a whole build, half were through
/// in 36 minutes over Bluetooth, which ends with the last file, and in 11 over
/// USB, which includes the update itself. The question names no times. #750,
/// #769.
///
/// With the Flipper plugged in as well, it asks which of the two to use.
/// Without, it says that a cable is faster - where there is USB at all - and
/// changes to the other question as soon as one is plugged in.
class InstallLinkDialog extends StatelessWidget {
  const InstallLinkDialog({super.key, required this.links});

  final LinkService links;

  /// The connection to install over, or null for no install.
  static Future<FlipperLink?> show(BuildContext context, LinkService links) =>
      showDialog<FlipperLink>(
        context: context,
        builder: (_) => InstallLinkDialog(links: links),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: links,
    builder: (context, _) {
      final colors = context.appColors;
      final strings = context.l10n;
      final plugged = links.cableBesideBluetooth != null;

      Widget answer(String label, Color color, FlipperLink? link) => TextButton(
        onPressed: () => Navigator.of(context).pop(link),
        child: Text(label, style: TextStyle(color: color)),
      );

      return AlertDialog(
        backgroundColor: colors.dialogBackground,
        title: Text(
          plugged ? strings.fwuBluetoothOrUsbTitle : strings.fwuBluetoothTitle,
          style: TextStyle(color: colors.dialogText),
        ),
        content: Text(
          plugged
              ? strings.fwuBluetoothOrUsbMessage
              : DeviceSettings.usbSupported
              ? strings.fwuBluetoothOrCableMessage
              : strings.fwuBluetoothMessage,
          style: TextStyle(color: colors.dialogText),
        ),
        actions: [
          answer(strings.commonCancel, colors.dialogMuted, null),
          if (plugged) ...[
            answer(
              strings.fwuOverBluetooth,
              colors.dialogText,
              FlipperLink.ble,
            ),
            answer(strings.fwuOverUsb, colors.accent, FlipperLink.usb),
          ] else
            answer(strings.commonInstall, colors.accent, FlipperLink.ble),
        ],
      );
    },
  );
}
