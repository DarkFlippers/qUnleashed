import 'package:flutter/material.dart';

import '../../../components/fit_text.dart';
import '../../../components/archive/ir_buttons.dart';
import '../../../components/cardlist.dart';
import '../../../components/sensitive_surface.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';

/// Picks the button of an infrared remote a home-screen widget will send, and
/// pops with it.
class IrButtonPage extends StatelessWidget {
  const IrButtonPage({super.key, required this.buttons});

  final List<IrButton> buttons;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        title: FitText.line(child: Text(context.l10n.homeWidgetPickButton)),
        backgroundColor: colors.background,
        surfaceTintColor: colors.transparent,
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 10),
        children: [
          GroupedCardList<IrButton>(
            items: buttons,
            cardPadding: const EdgeInsets.all(14),
            onTap: (button) =>
                () => Navigator.of(context).pop(button),
            itemBuilder: (_, button) => SensitiveText(
              button.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: colors.textPrimary, fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }
}
