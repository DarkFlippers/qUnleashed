import 'package:flutter/widgets.dart';
import 'package:re_editor/re_editor.dart';

import '../../../components/clipboard.dart';

/// Copies the selection, or the line the cursor is on, and says why when the
/// system refuses it. Tells whether it was copied.
Future<bool> editorCopy(
  BuildContext context,
  CodeLineEditingController controller,
) {
  final length = controller.selection.isCollapsed
      ? controller.extentLine.length
      : controller.selectedText.length;
  return tryCopy(
    context,
    '$length characters from the editor',
    controller.copy,
  );
}

/// Takes away what [editorCopy] copied, once it is on the clipboard.
///
/// The controller's own `cut` deletes without waiting for the copy, so a text
/// Android has no room for on the clipboard was gone from the file and was
/// nowhere else. #224
Future<void> editorCut(
  BuildContext context,
  CodeLineEditingController controller,
) async {
  final copied = controller.value;
  if (!await editorCopy(context, controller)) return;
  // Something was typed, or selected, while the system took the text: what
  // would go now is not what was copied. A page that has closed has no text.
  if (!context.mounted || controller.value != copied) return;
  if (copied.selection.isCollapsed) {
    controller.deleteSelectionLines();
  } else {
    controller.deleteSelection();
  }
}

/// Puts the clipboard's text where the cursor is, or in place of the selection.
///
/// The controller's own `paste` drops a failed read. #224
Future<void> editorPaste(
  BuildContext context,
  CodeLineEditingController controller,
) async {
  final text = await readClipboardText(context, '[TextEditor]');
  if (!context.mounted || text == null || text.isEmpty) return;
  controller.replaceSelection(text);
}

/// The same three for the keyboard, in place of the editor's own.
Map<Type, Action<Intent>> editorClipboardActions(
  BuildContext context,
  CodeLineEditingController controller,
) => {
  CodeShortcutCopyIntent: _ClipboardAction<CodeShortcutCopyIntent>(
    controller,
    (_) => editorCopy(context, controller),
  ),
  CodeShortcutCutIntent: _ClipboardAction<CodeShortcutCutIntent>(
    controller,
    (_) => editorCut(context, controller),
  ),
  CodeShortcutPasteIntent: _ClipboardAction<CodeShortcutPasteIntent>(
    controller,
    (_) => editorPaste(context, controller),
  ),
};

/// Leaves the keys to the input method while it is composing a character, as
/// the editor's own actions do.
class _ClipboardAction<T extends Intent> extends CallbackAction<T> {
  _ClipboardAction(this.controller, OnInvokeCallback<T> onInvoke)
    : super(onInvoke: onInvoke);

  final CodeLineEditingController controller;

  @override
  bool isEnabled(T intent) => !controller.isComposing;
}
