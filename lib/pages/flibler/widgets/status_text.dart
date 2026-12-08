import 'package:dartufbt/dartufbt.dart';

import '../../../services/localization/l10n.dart';

/// What the SDK on this computer is, as the Flibler screen's setup card and
/// the settings page both say it.
String sdkSummary(UfbtStatus status, L10n l10n) => status.sdkDeployed
    ? '${status.version ?? '—'} · ${status.target ?? '—'}'
    : l10n.fliblerNotInstalled;

/// What the toolchain on this computer is, against the one the SDK asks for.
String toolchainSummary(UfbtToolchainInfo toolchain, L10n l10n) =>
    toolchain.isUpToDate
    ? 'v${toolchain.installedVersion}'
    : toolchain.isDeployed
    // A folder without its VERSION file is v?, not vnull.
    ? 'v${toolchain.installedVersion ?? '?'} → v${toolchain.version}'
    : l10n.fliblerNotInstalled;
