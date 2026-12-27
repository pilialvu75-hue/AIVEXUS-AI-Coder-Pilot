import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:aivexus_original_updater/aivexus_original_updater.dart';

import 'coder_private_update.dart';
import 'coder_release_policy.dart';

/// Restricted custom inspection adapter derived from the Android updater host.
/// Not the original AndroidIntentHandler/manager contract. Native installation
/// is held until an immutable OS staging and consent lifecycle is qualified.
/// There is deliberately no default configured session or trusted signer.
/// Native PackageManager inspects installed and candidate identity; Android's
/// normal installer remains authoritative for actual installation.
class CoderAndroidNativeUpdatePort implements CoderNativeUpdatePort,CoderPredecessorBoundLaunchPort {
  CoderAndroidNativeUpdatePort({required this.config,required this.privateStagingRoot,
    MethodChannel? channel}):_channel=channel??const MethodChannel(
      'dev.aivexus.aivexus_ai_coder/update'){
    if(config.platform!=CoderPlatform.android||!config.usesPublicGithub) {
      throw const FormatException('Android public feed config required');
    }
  }
  final CoderPrivateFeedConfig config;
  final Directory privateStagingRoot;
  final MethodChannel _channel;
  static const target='dev.aivexus.aivexus_ai_coder';
  static const maximumBytes=CoderPrivateFeedConfig.androidPublicMaximumBytes;
  static final _nonce=RegExp(r'^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$');
  static final _version=RegExp(r'^\d{1,4}\.\d{1,4}\.\d{1,4}(?:-beta\.\d{1,4})?$');
  ({String path,String digest,int size,CoderNativeIdentity identity,
    CoderNativeIdentity predecessor})? _verified;

  /// Call only from an explicitly commissioned host. Does not check network,
  /// request Android permission, or start a session.
  static Future<Directory?> stagingRoot({MethodChannel? channel})async{
    try{
      final path=await (channel??const MethodChannel(
        'dev.aivexus.aivexus_ai_coder/update')).invokeMethod<String>('stagingRoot');
      if(path==null||path.isEmpty)return null;
      final root=Directory(path);
      if(await FileSystemEntity.type(root.path,followLinks:false)!=FileSystemEntityType.directory||
          root.absolute.path!=root.path||await root.resolveSymbolicLinks()!=root.path)return null;
      return root;
    }catch(_){return null;}
  }

  CoderNativeIdentity? _identity(Map<String,dynamic>? value){
    if(value==null||value['packageName']!=target||
        value['signatureSha256']!=config.signerSha256)return null;
    final version=value['versionName'],build=value['versionCode'];
    if(version is! String||_version.firstMatch(version)?.end!=version.length||
        build is! int||build<=0||build>2100000000)return null;
    return CoderNativeIdentity(target:target,version:version,build:build,
      signerSha256:config.signerSha256,osTrusted:true);
  }

  bool _sameTrustedIdentity(CoderNativeIdentity? left,CoderNativeIdentity right)=>
    left!=null&&left.osTrusted&&right.osTrusted&&
    left.target==right.target&&left.version==right.version&&
    left.build==right.build&&left.signerSha256==right.signerSha256;

  Future<bool> _staged(File file)async{
    final root=privateStagingRoot.absolute,parent=file.parent.absolute;
    return file.uri.pathSegments.last=='app-release.apk'&&
      parent.parent.path==root.path&&parent.uri.pathSegments.where((x)=>x.isNotEmpty).last.startsWith('public-candidate-')&&
      await FileSystemEntity.type(file.path,followLinks:false)==FileSystemEntityType.file&&
      await root.resolveSymbolicLinks()==root.path&&await parent.resolveSymbolicLinks()==parent.path&&
      await file.length()>0&&await file.length()<=maximumBytes;
  }

  @override Future<CoderNativeIdentity?> installed()async{
    try{return _identity(await _channel.invokeMapMethod<String,dynamic>('getInstallDiagnostics'));}
    catch(_){return null;}
  }

  Future<({CoderNativeIdentity identity,CoderNativeIdentity predecessor,
    String digest,int size,String nonce})?> _inspect(File file)async{
    if(!await _staged(file))return null;
    final current=await installed();
    if(current==null)return null;
    final value=await _channel.invokeMapMethod<String,dynamic>('verifyApk',{'apkPath':file.absolute.path});
    if(value==null)return null;
    final candidate=_identity(value);
    final nativePredecessor=_identity({
      'packageName':target,
      'versionName':value['predecessorVersionName'],
      'versionCode':value['predecessorVersionCode'],
      'signatureSha256':value['predecessorSignerSha256'],
    });
    if(!_sameTrustedIdentity(nativePredecessor,current))return null;
    final nonce=value['nonce'];
    if(nonce is! String||_nonce.firstMatch(nonce)?.end!=nonce.length||
      candidate==null||candidate.build<=current.build||
      const VersionComparator().compare(candidate.version,current.version)<0||
      value['valid']!=true||value['hasSplitConfig']!=false)return null;
    final size=await file.length();
    final digest=(await sha256.bind(file.openRead()).first).toString();
    if(value['sizeBytes']!=size||value['fileSha256']!=digest)return null;
    if(!_sameTrustedIdentity(await installed(),current))return null;
    return (identity:candidate,predecessor:current,digest:digest,size:size,nonce:nonce);
  }

  @override Future<CoderNativeIdentity?> inspect(File exactFile)async{
    _verified=null;
    try{
      final result=await _inspect(exactFile);
      if(result==null)return null;
      _verified=(path:exactFile.absolute.path,digest:result.digest,size:result.size,
        identity:result.identity,predecessor:result.predecessor);
      return result.identity;
    }catch(_){return null;}
  }

  // No handoff without the exact predecessor accepted by the coordinator.
  // An unbound request consumes the local inspection receipt.
  @override Future<bool> launch(File exactFile)async{
    _verified=null;
    return false;
  }

  @override Future<bool> launchBound(File exactFile,{required CoderNativeIdentity predecessor})async{
    final prior=_verified;_verified=null;
    if(prior==null||prior.path!=exactFile.absolute.path||
      !_sameTrustedIdentity(prior.predecessor,predecessor))return false;
    final Map<String,Object> arguments;
    try{
      final again=await _inspect(exactFile);
      if(again==null||again.digest!=prior.digest||again.size!=prior.size||
          again.identity.version!=prior.identity.version||again.identity.build!=prior.identity.build||
          again.identity.signerSha256!=prior.identity.signerSha256||
          !_sameTrustedIdentity(again.predecessor,predecessor))return false;
      // Send the newest native one-shot proof for the matching bytes.
      // Actual native implementation consumes it and fails closed (hold),
      // without a URI grant or installer intent. A future qualified host must
      // copy/hash/fsync an immutable OS session before requesting approval.
      arguments={
        'apkPath':prior.path,'fileSha256':prior.digest,'nonce':again.nonce,
        'signerSha256':prior.identity.signerSha256,
        'versionName':prior.identity.version,'versionCode':prior.identity.build,
        'predecessorVersionName':predecessor.version,'predecessorVersionCode':predecessor.build,
        'predecessorSignerSha256':predecessor.signerSha256,
      };
    }catch(_){return false;}
    // Only an explicit native false means rejection before handoff. Once
    // invoked, missing/failed replies cannot establish that the OS did not
    // accept the installer. Propagate uncertainty so the coordinator retains
    // protected staging; do not retry or report success.
    final launched=await _channel.invokeMethod<bool>('openApkInstaller',arguments);
    if(launched==null)throw StateError('Native installer handoff uncertain');
    return launched;
  }
}
