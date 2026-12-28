/// Firmware API version helpers shared by the catalog and the `.fap` checks.
(int, int)? parseApi(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final parts = raw.split('.');
  final major = int.tryParse(parts[0]);
  if (major == null) return null;
  final minor = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
  return (major, minor);
}

/// How well an app built for [api] fits a firmware with the API [target]: 2 for
/// one it was made for, 1 for one that may miss something, 0 for none.
///
/// The firmware refuses an app for another major version and no other. One for
/// a newer minor version loads, unless it needs a function that came with it.
int apiFit((int, int) api, (int, int) target) => api.$1 != target.$1
    ? 0
    : api.$2 > target.$2
    ? 1
    : 2;

int compareApi((int, int) a, (int, int) b) {
  if (a.$1 != b.$1) return a.$1.compareTo(b.$1);
  return a.$2.compareTo(b.$2);
}
