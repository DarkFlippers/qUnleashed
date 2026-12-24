import 'package:dartufbt/dartufbt.dart';

/// What [UfbtInstaller.status] would say: the SDK there or not, and the
/// toolchain at [toolchain] - null for none, or with [toolchainThere] a
/// folder with no VERSION file of its own - against [needs], the version the
/// SDK asks for, or ufbt's fallback when there is no SDK.
///
/// For `AssemblerController.readStatus`, which otherwise reads this machine's
/// own ~/.ufbt.
UfbtStatus ufbtStatus({
  bool sdk = false,
  String? toolchain,
  String needs = '39',
  bool toolchainThere = false,
}) => UfbtStatus(
  stateDir: '',
  downloadDir: '',
  toolchainDir: '',
  sdkDir: '',
  previousTask: sdk
      ? SdkDeployTask(hwTarget: 'f7', params: const {'version': '0.88.1'})
      : null,
  toolchain: UfbtToolchainInfo(
    archDir: '',
    version: needs,
    url: '',
    installedVersion: toolchain,
    isDeployed: toolchain != null || toolchainThere,
  ),
);
