import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:aivexus_original_updater/aivexus_original_updater.dart';

import 'coder_release_policy.dart';
import 'coder_installed_version.dart';

/// No default endpoint, network credential, native signer or installer.
/// A commissioned host must supply all three through an owner-private transport.
abstract interface class CoderPrivateFeed {
  Future<String> readManifest(Uri exactUri, {required int maximumBytes});
  /// Transport must authenticate owner, forbid redirects to unapproved origins,
  /// stream within advertised length and stage in protected app-private storage.
  Future<File> download(Uri exactUri, {required String exactName,
    required int maximumBytes});
}

/// Optional lifecycle restricted to the transport's own issued staging.
/// keepForInstaller covers an actual OR uncertain OS handoff; callers must
/// not remove bytes until a qualified native installer lifecycle retires them.
abstract interface class CoderStagedCandidateLifecycle {
  Future<void> finishCandidate(File candidate,{required bool keepForInstaller});
}

class CoderNativeIdentity {
  const CoderNativeIdentity({required this.target,required this.version,
    required this.build,required this.signerSha256,required this.osTrusted});
  final String target,version,signerSha256;
  final int build;
  final bool osTrusted;
}

/// Native host must verify the actual package and trusted signer independently
/// (Android package/signature continuity; Windows valid Authenticode chain).
/// launch() uses the original native update installer, ordinary OS approval,
/// and protected staging; it must never accept unrelated paths or bypass OS.
abstract interface class CoderNativeUpdatePort {
  Future<CoderNativeIdentity?> installed();
  Future<CoderNativeIdentity?> inspect(File exactFile);
  Future<bool> launch(File exactFile);
}

/// Optional native handoff bound to the exact predecessor accepted by the
/// coordinator. The port must consume its one-use inspected receipt and compare
/// this identity again after native Setup verification, before requesting launch.
abstract interface class CoderPredecessorBoundLaunchPort {
  Future<bool> launchBound(File exactFile,{required CoderNativeIdentity predecessor});
}

class CoderPrivateFeedConfig {
  CoderPrivateFeedConfig({required this.origin, required this.platform,
    required this.signerSha256}) : usesPublicGithub=false {
    if(origin.scheme!='https' || origin.host.isEmpty ||
        origin.userInfo.isNotEmpty || origin.hasQuery || origin.hasFragment ||
        origin.path.isNotEmpty || origin.hasPort ||
        !_sha(signerSha256)) throw const FormatException('Unapproved feed configuration');
  }
  CoderPrivateFeedConfig.publicGithub({required this.platform, required this.signerSha256})
    : origin=Uri.parse('https://github.com'),usesPublicGithub=true {
    if(!_sha(signerSha256)) throw const FormatException('Unapproved signer');
  }
  final bool usesPublicGithub;
  final Uri origin;
  final CoderPlatform platform;
  final String signerSha256;
  static const repository='pilialvu75-hue/AIVEXUS-AI-Coder-Pilot';
  static const androidPublicMaximumBytes=256*1024*1024;
  int get publicMaximumBytes=>platform==CoderPlatform.android
    ?androidPublicMaximumBytes:2000000000;
  String get target => platform==CoderPlatform.android
    ? 'dev.aivexus.aivexus_ai_coder'
    : '196F552C-AD0D-42C5-9D10-3464E08E9C0B';
  String get assetRoot => usesPublicGithub
    ? 'https://github.com/$repository/releases/download/'
    : '${origin.origin}/updates/ai-coder/$repository/';
  Uri get manifestUri => usesPublicGithub
    ? Uri.parse('https://api.github.com/repos/$repository/releases?per_page=20')
    : Uri.parse('${origin.origin}/updates/ai-coder/$repository/${platform.name}/beta.json');
}

bool _exact(RegExp pattern,String text)=>pattern.firstMatch(text)?.end==text.length;
bool _sha(String text)=>_exact(RegExp(r'^[a-f0-9]{64}$'),text);
bool _commit(String text)=>_exact(RegExp(r'^[a-f0-9]{40}$'),text);

enum PrivateUpdateState { unavailable,current,stale,candidate,invalid,launchRequested }

class CoderPrivateReceipt {
  const CoderPrivateReceipt._(this.manifest,this.version,this.sourceCommit,this.name,
    this.url,this.size,this.sha256,this._installedVersion,this._installedBuild);
  final UpdateManifest manifest;
  final String version,sourceCommit,name,sha256;
  final Uri url;
  final int size;
  final String _installedVersion;
  final int _installedBuild;
}

/// Coordinator intentionally has no singleton/global enable state. No installed
/// version is advanced until a future native read proves actual installation.
class CoderPrivateUpdateSession {
  CoderPrivateUpdateSession({required this.config,required this.feed,
    required this.native});
  final CoderPrivateFeedConfig config;
  final CoderPrivateFeed feed;
  final CoderNativeUpdatePort native;
  CoderPrivateReceipt? _candidate;
  bool _busy=false;
  CoderPrivateReceipt? get candidate=>_candidate;

  bool _matches(CoderNativeIdentity? identity,String version,int build) =>
    identity!=null && identity.target==config.target &&
    identity.version==version && identity.build==build &&
    identity.osTrusted && identity.signerSha256==config.signerSha256;

  /// Local preflight only. No manifest read, download or native install.
  /// check() and install() independently repeat the predecessor gate.
  Future<bool> canCheck(CoderInstalledVersion? installed) async {
    try {
      final build=int.tryParse(installed?.buildNumber??'');
      return installed!=null && build!=null &&
          _matches(await native.installed(),installed.version,build);
    } catch (_) {
      return false;
    }
  }

  Future<PrivateUpdateState> check(CoderInstalledVersion? installed) async {
    if(_busy)return PrivateUpdateState.unavailable;
    _busy=true;_candidate=null;
    try{
      final build=int.tryParse(installed?.buildNumber??'');
      if(installed==null||build==null||
        !_matches(await native.installed(),installed.version,build)) {
        return PrivateUpdateState.unavailable;
      }
      final text=await feed.readManifest(config.manifestUri,maximumBytes:8192);
      if(utf8.encode(text).length>8192)return PrivateUpdateState.invalid;
      final decoded=jsonDecode(text);
      if(decoded is! Map<String,dynamic>)return PrivateUpdateState.invalid;
      final fields={'schema','repository','target','platform','source_commit',
        'signer_sha256','version','versionCode','channel','min_supported',
        'asset_url','asset_name','asset_size','asset_sha256'};
      // Strict flat response, no duplicate JSON keys or unexpected data.
      if(decoded.keys.toSet().difference(fields).isNotEmpty||
        fields.difference(decoded.keys.toSet()).isNotEmpty||
        RegExp(r'"(?:[^"\\]|\\.)*"\s*:').allMatches(text).length!=fields.length||
        decoded['schema'] is! int||decoded['schema']!=1||decoded['repository']!=CoderPrivateFeedConfig.repository||
        decoded['target']!=config.target||decoded['platform']!=config.platform.name||
        decoded['source_commit'] is! String||!_commit(decoded['source_commit'] as String)||
        decoded['signer_sha256']!=config.signerSha256||
        decoded['channel']!='beta')return PrivateUpdateState.invalid;
      if(config.usesPublicGithub && (decoded['asset_size'] is! int ||
          (decoded['asset_size'] as int)>config.publicMaximumBytes))return PrivateUpdateState.invalid;
      final name=config.platform==CoderPlatform.android?'apk':'windows';
      final policy=CoderReleasePolicy(platform:config.platform,
        channel:ReleaseChannel.beta,installedVersion:installed.version,
        installedBuild:build,approvedAssetRoot:config.assetRoot);
      final result=policy.check(jsonEncode({
        'version':decoded['version'],'versionCode':decoded['versionCode'],
        'channel':decoded['channel'],'min_supported':decoded['min_supported'],
        '${name}_url':decoded['asset_url'],'${name}_file_name':decoded['asset_name'],
        '${name}_size_bytes':decoded['asset_size'],'${name}_sha256':decoded['asset_sha256'],
      }),commissioned:true);
      // A valid manifest can still be stale against an external update
      // or changed trust while the transport was awaited. Never display an
      // offer (or current/stale status) for a different predecessor.
      if(!_matches(await native.installed(),installed.version,build))
        return PrivateUpdateState.unavailable;
      if(result.state==CoderUpdateState.current)return PrivateUpdateState.current;
      if(result.state==CoderUpdateState.stale)return PrivateUpdateState.stale;
      if(result.state!=CoderUpdateState.candidate)return PrivateUpdateState.invalid;
      _candidate=CoderPrivateReceipt._(result.manifest!,decoded['version'] as String,decoded['source_commit'] as String,
        decoded['asset_name'] as String,Uri.parse(decoded['asset_url'] as String),
        decoded['asset_size'] as int,decoded['asset_sha256'] as String,installed.version,build);
      return PrivateUpdateState.candidate;
    } catch(_){return PrivateUpdateState.unavailable;}
    finally{_busy=false;}
  }

  Future<bool> _matchesBytes(File file,CoderPrivateReceipt receipt) async {
    // The independently commissioned transport owns an app-private staging
    // directory; never trust a shared Downloads-path or a link.
    if(file.uri.pathSegments.last!=receipt.name||
        await FileSystemEntity.type(file.path,followLinks:false)!=FileSystemEntityType.file||
        await file.length()!=receipt.size)return false;
    return (await sha256.bind(file.openRead()).first).toString()==receipt.sha256;
  }

  Future<PrivateUpdateState> install(CoderPrivateReceipt receipt,
      CoderInstalledVersion? installed,{required bool confirmed}) async {
    if(!confirmed||_busy||!identical(receipt,_candidate))return PrivateUpdateState.unavailable;
    _busy=true;
    // A launch or uncertain/failed install consumes this local offer; check
    // again rather than automatically retrying or claiming installation.
    _candidate=null;
    File? staged;
    var keepForInstaller=false;
    try{
      final build=int.tryParse(installed?.buildNumber??'');
      if(installed==null||build==null||installed.version!=receipt._installedVersion||
        build!=receipt._installedBuild||
        !_matches(await native.installed(),receipt._installedVersion,receipt._installedBuild))return PrivateUpdateState.unavailable;
      final file=await feed.download(receipt.url,exactName:receipt.name,maximumBytes:receipt.size);
      staged=file;
      if(!await _matchesBytes(file,receipt))return PrivateUpdateState.invalid;
      if(!_matches(await native.inspect(file),receipt.version,
        receipt.manifest.versionCode!))return PrivateUpdateState.invalid;
      // Re-read bytes after verification. Actual launch port must atomically
      // retain trusted staging and repeat OS signature/native package checks.
      if(!await _matchesBytes(file,receipt))return PrivateUpdateState.invalid;
      // An external update during download/inspection invalidates the consent
      // for this exact predecessor. Never reuse the offer or downgrade it.
      final predecessor=await native.installed();
      if(!_matches(predecessor,receipt._installedVersion,receipt._installedBuild))
        return PrivateUpdateState.unavailable;
      // A thrown/uncertain native handoff must never cause premature deletion.
      keepForInstaller=true;
      final port=native;
      final launched=port is CoderPredecessorBoundLaunchPort
        ?await (port as CoderPredecessorBoundLaunchPort).launchBound(file,predecessor:predecessor!)
        :await port.launch(file);
      keepForInstaller=launched;
      return launched?PrivateUpdateState.launchRequested:PrivateUpdateState.unavailable;
    } catch(_){return PrivateUpdateState.unavailable;}
    finally{
      final lifecycle=feed;
      if(staged!=null&&lifecycle is CoderStagedCandidateLifecycle){
        try{await (lifecycle as CoderStagedCandidateLifecycle).finishCandidate(staged,keepForInstaller:keepForInstaller);}
        catch(_){/* Never touch unrelated files or report installation success. */}
      }
      _busy=false;
    }
  }
}
