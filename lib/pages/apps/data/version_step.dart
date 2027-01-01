/// What an app's version is shown as: [installed], and after an arrow what an
/// update would make of it, when there is one in [offered].
///
/// The same version built again, for another firmware, is an update too, and
/// has nothing to put an arrow between. [installed] is null for an app with no
/// copy on this device to read it from, and then [offered] stands alone.
String versionStep(String? installed, String? offered) {
  if (offered == null || offered.isEmpty) return installed ?? '—';
  if (installed == null || installed == offered) return offered;
  return '$installed → $offered';
}
