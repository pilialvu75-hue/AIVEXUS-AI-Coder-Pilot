import 'dart:convert';
import 'package:aivexus_original_updater/aivexus_original_updater.dart';

/// No feed or installer is enabled here. The original manifest parser and
/// version comparator are reused; the client adds its own release identity
/// preflight. A valid metadata fixture is not a trusted package or real update.
enum CoderPlatform { android, windows }
enum CoderUpdateState { notCommissioned, invalid, current, stale, candidate }

class CoderUpdateReceipt {
  const CoderUpdateReceipt(this.state, {this.manifest});
  final CoderUpdateState state;
  final UpdateManifest? manifest;
}

class CoderReleasePolicy {
  const CoderReleasePolicy({required this.platform, required this.channel,
    required this.installedVersion, required this.installedBuild,
    this.approvedAssetRoot = _root});
  final CoderPlatform platform;
  final ReleaseChannel channel;
  final String installedVersion;
  final int installedBuild;
  /// Trusted host configuration, never supplied by a manifest.
  final String approvedAssetRoot;

  static const _comparator = VersionComparator();
  static const _root = 'https://github.com/pilialvu75-hue/'
      'AIVEXUS-AI-Coder-Pilot/releases/download/';
  static final _version = RegExp(r'^\d{1,4}\.\d{1,4}\.\d{1,4}(?:-beta\.\d{1,4})?$');
  static final _sha = RegExp(r'^[a-f0-9]{64}$');
  static bool _exact(RegExp pattern, String value) =>
      pattern.firstMatch(value)?.end == value.length;
  static bool _build(Object? value) =>
      value is int && value > 0 && value <= 2100000000;

  CoderUpdateReceipt check(String? publishedManifest, {bool commissioned = false}) {
    // Default cannot accidentally consider existing pilot Actions artifacts
    // or a public release link an authorized feed.
    if (!commissioned || publishedManifest == null) {
      return const CoderUpdateReceipt(CoderUpdateState.notCommissioned);
    }
    const invalid = CoderUpdateReceipt(CoderUpdateState.invalid);
    if (publishedManifest.length > 8192 ||
        !_exact(_version, installedVersion) || !_build(installedBuild) ||
        (channel != ReleaseChannel.stable && channel != ReleaseChannel.beta)) return invalid;
    try {
      final raw = jsonDecode(publishedManifest);
      if (raw is! Map<String, dynamic>) return invalid;
      final version = raw['version'];
      final build = raw['versionCode'];
      final minSupported = raw['min_supported'];
      final name = platform == CoderPlatform.android ? 'apk' : 'windows';
      final keys = {
        'version', 'versionCode', 'channel', 'min_supported',
        '${name}_url', '${name}_file_name', '${name}_size_bytes',
        '${name}_sha256',
      };
      // Only a closed, platform-specific manifest. Never log upstream
      // payloads, accept other app metadata, or accept unreviewed URLs.
      if (raw.keys.toSet().difference(keys).isNotEmpty ||
          keys.difference(raw.keys.toSet()).isNotEmpty ||
          version is! String || !_exact(_version, version) || !_build(build) ||
          minSupported is! String || !_exact(_version, minSupported) ||
          (raw['channel'] != 'stable' && raw['channel'] != 'beta') ||
          raw['channel'] != (version.contains('-beta.') ? 'beta' : 'stable')) return invalid;
      final file = platform == CoderPlatform.android
          ? 'app-release.apk'
          : 'AIVEXUS-AI-Coder-$version-x64-Setup.exe';
      final tag = 'v$version+$build';
      final expectedUrl = '$approvedAssetRoot$tag/$file';
      final digest = raw['${name}_sha256'];
      final size = raw['${name}_size_bytes'];
      if (raw['${name}_url'] != expectedUrl ||
          raw['${name}_file_name'] != file ||
          digest is! String || !_exact(_sha, digest) ||
          size is! int || size < 65536 || size > 2000000000) return invalid;
      final manifest = UpdateManifest.fromJson(raw);
      if (!channel.allows(manifest.channel) ||
          !manifest.isCompatibleWith(currentVersion: installedVersion,
            comparator: _comparator)) return invalid;
      final compare = _comparator.compare(manifest.version, installedVersion);
      final latestBuild = manifest.versionCode!;
      if (compare == 0 && latestBuild == installedBuild) {
        return const CoderUpdateReceipt(CoderUpdateState.current);
      }
      if (compare < 0 || latestBuild <= installedBuild) {
        return const CoderUpdateReceipt(CoderUpdateState.stale);
      }
      // Candidate only. Download, size/hash recheck, native package identity,
      // trusted signature and OS consent remain independent install gates.
      return CoderUpdateReceipt(CoderUpdateState.candidate, manifest: manifest);
    } catch (_) {
      return invalid;
    }
  }
}
