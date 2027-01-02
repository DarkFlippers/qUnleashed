import 'package:flutter/material.dart';

import '../../../components/fit_text.dart';
import '../../../components/cardlist.dart';
import '../../../components/choice_row.dart';
import '../../../services/localization/controller.dart';
import '../../../services/localization/l10n.dart';
import '../../../theme/theme.dart';

class LanguageSettingsPage extends StatelessWidget {
  const LanguageSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = QLocaleController.instance;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final colors = context.appColors;
        final strings = context.l10n;
        final entries = <Locale?>[null, ...QLocaleController.supported];
        return Scaffold(
          backgroundColor: colors.background,
          appBar: AppBar(
            title: FitText.line(child: Text(strings.settingsLanguageTitle)),
            backgroundColor: colors.background,
            surfaceTintColor: colors.transparent,
          ),
          body: ListView(
            padding: const EdgeInsets.symmetric(vertical: 10),
            children: [
              GroupedCardList<Locale?>(
                items: entries,
                onTap: (locale) =>
                    () => controller.setLocale(locale),
                itemBuilder: (context, locale) => ChoiceRow(
                  title: locale == null
                      ? strings.languageSystemDefault
                      : QLocaleController.nameOf(locale),
                  subtitle: locale == null
                      ? strings.languageSystemDefaultSubtitle
                      : locale.toLanguageTag(),
                  selected: controller.locale == locale,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
