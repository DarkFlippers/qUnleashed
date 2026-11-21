// A single-choice setting: its options, an optional typed-in value, and the
// two ways it is picked - a radio dialog on a phone, an inline radio group on
// a desktop. Moved out of Settings -> Apps (#472) so other settings pages can
// share one picker instead of each drawing its own.
import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/guarded.dart';
import '../../services/localization/l10n.dart';
import '../../theme/theme.dart';
import '../cardlist.dart';

/// One option of a [QChoiceSpec]: the value it stands for, its title and,
/// if it has one, a line under it.
class QChoiceOption<T> {
  const QChoiceOption(this.value, this.title, {this.subtitle});

  final T value;
  final String title;
  final String? subtitle;
}

/// A value outside the options, typed in: the hostname under "Private DNS
/// provider" in Android.
class QChoiceCustom<T> {
  const QChoiceCustom({
    required this.value,
    required this.label,
    required this.display,
    required this.text,
    required this.hint,
    required this.parse,
    required this.invalid,
  });

  final T value;
  final String label;

  /// How the row names the custom value while it is the current one.
  final String display;

  /// What the field starts with.
  final String text;
  final String hint;

  /// The value the text stands for, or null when it is not a valid one.
  final String? Function(String text) parse;

  /// Shown under the field when [parse] refused the text.
  final String invalid;
}

/// What a choice returned. [text] is the parsed field when the custom value
/// was picked, null otherwise.
typedef QChoice<T> = ({T value, String? text});

/// A single-choice setting.
///
/// On a phone it is one row of its group: the current option under the
/// title, and a tap opens a radio list in a dialog; with a [custom] value the
/// dialog has the field under the last option and waits for Save.
///
/// On a desktop it is a group of its own in the Material 3 segmented list
/// shape (SegmentedListItem): each option is a piece of the group with the
/// radio leading and the whole piece clickable.
class QChoiceSpec<T> {
  const QChoiceSpec({
    required this.icon,
    required this.title,
    required this.current,
    required this.options,
    this.custom,
    required this.what,
    required this.apply,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final T current;
  final List<QChoiceOption<T>> options;
  final QChoiceCustom<T>? custom;

  /// What [guarded] logs a failed [apply] under.
  final String what;
  final Future<void> Function(QChoice<T> choice) apply;
  final bool enabled;

  /// How the setting's row names the current value.
  String get currentTitle {
    final index = options.indexWhere((option) => option.value == current);
    if (index >= 0) return options[index].title;
    final custom = this.custom;
    return custom != null && current == custom.value ? custom.display : '';
  }

  /// What tapping the setting's row does on a phone: a radio list in a
  /// [QChoiceDialog], and [apply] with what was picked. Null while the
  /// setting is not [enabled].
  VoidCallback? openDialog(BuildContext context) => enabled
      ? _run(what, () async {
          final choice = await showDialog<QChoice<T>>(
            context: context,
            barrierColor: context.appColors.dialogBarrier,
            builder: (_) => QChoiceDialog<T>(
              title: title,
              current: current,
              options: options,
              custom: custom,
            ),
          );
          if (choice != null) await apply(choice);
        })
      : null;

  /// The setting on a desktop: a [QChoiceGroup] of its own.
  Widget desktopGroup() => QChoiceGroup<T>(key: ValueKey(title), spec: this);
}

/// An option piece: the radio's 40 px box starts 6 px in, so its circle sits
/// on the 16 px edge the other rows use, and the text starts at 56 px, where
/// a list item's headline goes after a leading element.
const EdgeInsets _kOptionPadding = EdgeInsets.fromLTRB(6, 8, 16, 8);

/// A [QChoiceSpec] on a desktop: its options as the pieces of one group,
/// the radio leading and the whole piece clickable, with the custom value's
/// field under the last one. A pick is applied at once; the field waits for
/// its check button or Enter.
class QChoiceGroup<T> extends StatefulWidget {
  const QChoiceGroup({super.key, required this.spec});

  final QChoiceSpec<T> spec;

  @override
  State<QChoiceGroup<T>> createState() => _QChoiceGroupState<T>();
}

class _QChoiceGroupState<T> extends State<QChoiceGroup<T>> {
  late final _text = TextEditingController(
    text: widget.spec.custom?.text ?? '',
  );
  final _focus = FocusNode();

  /// The custom option while its field has not been saved yet.
  bool _editing = false;
  String? _error;

  QChoiceSpec<T> get _spec => widget.spec;

  bool _isCustom(T value) =>
      _spec.custom != null && value == _spec.custom!.value;

  T get _shown =>
      _editing && _spec.custom != null ? _spec.custom!.value : _spec.current;

  @override
  void didUpdateWidget(covariant QChoiceGroup<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final text = _spec.custom?.text ?? '';
    if (!_focus.hasFocus && text != (oldWidget.spec.custom?.text ?? '')) {
      _text.text = text;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _select(T? value) {
    if (value == null || !_spec.enabled) return;
    if (_isCustom(value)) {
      setState(() {
        _editing = !_isCustom(_spec.current);
        _error = null;
      });
      _focus.requestFocus();
      return;
    }
    setState(() {
      _editing = false;
      _error = null;
    });
    if (value != _spec.current) {
      _run(_spec.what, () => _spec.apply((value: value, text: null)))();
    }
  }

  void _save() {
    final custom = _spec.custom;
    if (custom == null) return;
    final parsed = custom.parse(_text.text.trim());
    if (parsed == null) {
      setState(() => _error = custom.invalid);
      return;
    }
    setState(() {
      _editing = false;
      _error = null;
    });
    _focus.unfocus();
    _run(_spec.what, () => _spec.apply((value: custom.value, text: parsed)))();
  }

  Widget _piece(BuildContext context, T value, String title, String? sub) {
    final colors = context.appColors;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: Row(
        children: [
          Radio<T>(value: value, enabled: _spec.enabled),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: _spec.enabled
                        ? colors.textPrimary
                        : colors.textMuted,
                    fontSize: 16,
                    height: 1.2,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (sub != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    sub,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textMuted,
                      fontSize: 14,
                      height: 1.2,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _field(BuildContext context, QChoiceCustom<T> custom) => Padding(
    padding: const EdgeInsets.fromLTRB(50, 4, 0, 4),
    child: TextField(
      controller: _text,
      focusNode: _focus,
      enabled: _spec.enabled,
      keyboardType: TextInputType.url,
      autocorrect: false,
      onChanged: (_) {
        if (_error != null) setState(() => _error = null);
      },
      onSubmitted: (_) => _save(),
      decoration: InputDecoration(
        isDense: true,
        hintText: custom.hint,
        errorText: _error,
        errorMaxLines: 3,
        suffixIcon: IconButton(
          tooltip: context.l10n.commonSave,
          icon: const Icon(Icons.check),
          color: context.appColors.accent,
          onPressed: _spec.enabled ? _save : null,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final custom = _spec.custom;
    final options = _spec.options;
    // The custom value is the last piece, after the options.
    final pieces = [
      for (var i = 0; i < options.length; i++) i,
      if (custom != null) options.length,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RadioGroup<T>(
          groupValue: _shown,
          onChanged: _select,
          child: GroupedCardList<int>(
            title: _spec.title,
            cardPadding: _kOptionPadding,
            items: pieces,
            onTap: (i) => _spec.enabled
                ? () => _select(
                    i < options.length ? options[i].value : custom!.value,
                  )
                : null,
            itemBuilder: (context, i) {
              if (i < options.length) {
                final option = options[i];
                return _piece(
                  context,
                  option.value,
                  option.title,
                  option.subtitle,
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _piece(
                    context,
                    custom!.value,
                    custom.label,
                    _isCustom(_spec.current) && !_editing
                        ? custom.display
                        : null,
                  ),
                  if (_isCustom(_shown)) _field(context, custom),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

/// A [QChoiceSpec] on a phone: a radio list in an [AlertDialog]. Without a
/// custom value a tap on an option closes it with that option; with one it
/// waits for Save, and pops null on Cancel.
class QChoiceDialog<T> extends StatefulWidget {
  const QChoiceDialog({
    super.key,
    required this.title,
    required this.current,
    required this.options,
    required this.custom,
  });

  final String title;
  final T current;
  final List<QChoiceOption<T>> options;
  final QChoiceCustom<T>? custom;

  @override
  State<QChoiceDialog<T>> createState() => _QChoiceDialogState<T>();
}

class _QChoiceDialogState<T> extends State<QChoiceDialog<T>> {
  static const _tilePadding = EdgeInsets.symmetric(horizontal: 12);

  late T _choice = widget.current;
  late final _text = TextEditingController(text: widget.custom?.text ?? '');
  final _focus = FocusNode();
  String? _error;

  bool get _customPicked =>
      widget.custom != null && _choice == widget.custom!.value;

  void _choose(T? value) {
    if (value == null) return;
    if (widget.custom == null) {
      Navigator.of(context).pop((value: value, text: null));
      return;
    }
    setState(() {
      _choice = value;
      _error = null;
    });
    if (_customPicked) _focus.requestFocus();
  }

  void _save() {
    final custom = widget.custom;
    if (custom == null || !_customPicked) {
      Navigator.of(context).pop((value: _choice, text: null));
      return;
    }
    final parsed = custom.parse(_text.text.trim());
    if (parsed == null) {
      setState(() => _error = custom.invalid);
      return;
    }
    Navigator.of(context).pop((value: _choice, text: parsed));
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final colors = context.appColors;
    final custom = widget.custom;
    return AlertDialog(
      title: Text(widget.title),
      contentPadding: const EdgeInsets.only(top: 12),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: RadioGroup<T>(
            groupValue: _choice,
            onChanged: _choose,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final option in widget.options)
                  RadioListTile<T>(
                    value: option.value,
                    contentPadding: _tilePadding,
                    title: Text(option.title),
                    subtitle: option.subtitle == null
                        ? null
                        : Text(
                            option.subtitle!,
                            style: TextStyle(color: colors.textMuted),
                          ),
                  ),
                if (custom != null) ...[
                  RadioListTile<T>(
                    value: custom.value,
                    contentPadding: _tilePadding,
                    title: Text(custom.label),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                    child: TextField(
                      controller: _text,
                      focusNode: _focus,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      onTap: () => _choose(custom.value),
                      // Typing picks the option too, or Save would keep the
                      // radio that was on while the text went unused.
                      onChanged: (_) {
                        if (!_customPicked) {
                          _choose(custom.value);
                        } else if (_error != null) {
                          setState(() => _error = null);
                        }
                      },
                      onSubmitted: (_) => _save(),
                      decoration: InputDecoration(
                        hintText: custom.hint,
                        errorText: _error,
                        errorMaxLines: 3,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(s.commonCancel),
        ),
        if (custom != null)
          TextButton(onPressed: _save, child: Text(s.commonSave)),
      ],
    );
  }
}

VoidCallback _run(String what, Future<void> Function() action) =>
    () => unawaited(guarded(what, action));
