import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../../../components/save_file.dart';

/// Saves [text] to a file the user picks, as [saveToPickedFile] does.
///
/// The device logs page and the CLI both save what they show this way.
Future<void> saveTextToPickedFile(
  BuildContext context, {
  required String text,
  required String fileName,
  required String dialogTitle,
  required String savedMessage,
  required String failedMessage,
  required String logTag,
}) => saveToPickedFile(
  context,
  bytes: utf8.encode(text),
  fileName: fileName,
  dialogTitle: dialogTitle,
  savedMessage: savedMessage,
  failedMessage: failedMessage,
  logTag: logTag,
);

/// `<prefix>-20261207-153012.txt`, from the local time [at].
String stampedFileName(String prefix, DateTime at) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '$prefix-${at.year}${two(at.month)}${two(at.day)}'
      '-${two(at.hour)}${two(at.minute)}${two(at.second)}.txt';
}
