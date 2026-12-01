import 'package:flutter/material.dart';

import '../../../components/icon.dart';

class DeviceNavigateIcon extends StatelessWidget {
  const DeviceNavigateIcon({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: SizedBox(
        width: 14,
        height: 14,
        child: QSvg('assets/ic/nav/navigate.svg', color: color),
      ),
    );
  }
}
