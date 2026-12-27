import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../components/dialogs/connection.dart';
import '../../../../components/notice.dart';
import '../../../../services/connection/link_service.dart';
import '../../../../services/guarded.dart';
import '../../../../services/localization/l10n.dart';
import '../../../../theme/theme.dart';

/// Offers the cable when the Flipper on screen is connected over Bluetooth and
/// plugged in as well: see [LinkService.usbOffer] for when. #769.
class UsbOfferCard extends StatelessWidget {
  const UsbOfferCard({super.key, required this.links});

  final LinkService links;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: links,
    builder: (_, _) {
      final cable = links.usbOffer;
      if (cable == null) return const SizedBox.shrink();
      final strings = context.l10n;
      final tone = context.appColors.info;
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        child: SizedBox(
          width: double.infinity,
          child: NoticeCard(
            tone: tone,
            icon: Icons.usb,
            title: strings.usbOfferTitle,
            body: strings.usbOfferBody,
            action: noticeAction(
              context: context,
              tone: tone,
              label: strings.usbOfferSwitch,
              // This card's own context: the notice is gone as soon as the
              // cable is being opened, and an error is shown after that.
              onPressed: () => unawaited(
                guarded(
                  '[Links] switch to the offered cable',
                  () => connectLinkEntry(context, links, cable),
                ),
              ),
            ),
            dismiss: noticeDismiss(
              context: context,
              label: strings.permissionDismiss,
              onPressed: links.dismissUsbOffer,
            ),
          ),
        ),
      );
    },
  );
}
