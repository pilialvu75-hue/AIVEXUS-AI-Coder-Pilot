import 'package:package_info_plus/package_info_plus.dart';

/// Native package metadata of this installation, not an update feed receipt.
class CoderInstalledVersion {
  const CoderInstalledVersion(this.version, this.buildNumber);
  final String version;
  final String buildNumber;

  String get label => buildNumber.isEmpty
      ? '$version (build non disponibile)'
      : '$version+$buildNumber';

  static Future<CoderInstalledVersion?> read() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final version = info.version.trim();
      final build = info.buildNumber.trim();
      if (version.isEmpty || version.length > 64 || build.length > 64) return null;
      return CoderInstalledVersion(version, build);
    } catch (_) {
      // Unavailable platform metadata is not evidence of installed version.
      return null;
    }
  }
}
