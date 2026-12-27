import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:aivexus_original_updater/aivexus_original_updater.dart';

import 'coder_private_update.dart';
import 'coder_release_policy.dart';

enum WindowsPeStatus { verified, osRejected, unavailable }
class WindowsPeInspection {
  const WindowsPeInspection(this.status,{this.proof,this.diagnostic});
  final WindowsPeStatus status;
  final WindowsPeProof? proof;
  final String? diagnostic;
}

/// Result of the Windows signature/PE inspection. Positive tests inject
/// synthetic objects; only WindowsPeProof.read calls the actual OS verifier.
class WindowsPeProof {
  const WindowsPeProof({required this.signer,required this.product,
    required this.description,required this.productVersion,required this.major,
    required this.minor,required this.patch,required this.build});
  final String signer,product,description,productVersion;
  final int major,minor,patch,build;

  static const _script=r'''
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$stage=11
try {
  $path=$env:AIVEXUS_CODER_VERIFIED_FILE
  if(-not [IO.Path]::IsPathRooted($path)) { exit 2 }
  $stage=12
  # Import the OS module from the fixed system PowerShell installation; do
  # not let an inherited PowerShell 7/user PSModulePath select a module.
  Import-Module -Name (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Security\Microsoft.PowerShell.Security.psd1') -ErrorAction Stop
  $stage=13
  $sig=Microsoft.PowerShell.Security\Get-AuthenticodeSignature -LiteralPath $path
  $stage=14
  # The OS validates Authenticode trust. Do not accept a catalog signature,
  # self-signed/untrusted publisher, missing timestamp or unavailable status.
  if($sig.Status.ToString() -cne 'Valid' -or
     $sig.SignatureType.ToString() -cne 'Authenticode' -or
     $null -eq $sig.SignerCertificate -or $null -eq $sig.TimeStamperCertificate) { exit 3 }
  $stage=15
  $cert=$sig.SignerCertificate
  $eku=@($cert.Extensions | Where-Object {$_.Oid.Value -eq '2.5.29.37'} |
    ForEach-Object {$_.EnhancedKeyUsages} | Where-Object {$_.Value -eq '1.3.6.1.5.5.7.3.3'})
  if($eku.Count -ne 1) { exit 3 }
  $sha=[Security.Cryptography.SHA256]::Create()
  try { $fingerprint=([BitConverter]::ToString($sha.ComputeHash($cert.RawData))).Replace('-','').ToLowerInvariant() }
  finally { $sha.Dispose() }
  $stage=16
  $info=[Diagnostics.FileVersionInfo]::GetVersionInfo($path)
  [pscustomobject]@{
    signer=$fingerprint; product=$info.ProductName; description=$info.FileDescription
    productVersion=$info.ProductVersion; major=$info.FileMajorPart
    minor=$info.FileMinorPart; patch=$info.FileBuildPart; build=$info.FilePrivatePart
  } | ConvertTo-Json -Compress
} catch { exit $stage }
''';

  /// Fixed system PowerShell invocation, no caller script, no execution policy
  /// changes, no certificate installation or raw command/output logging.
  static Future<WindowsPeProof?> read(File file) async=>(await inspectOs(file)).proof;

  static Future<WindowsPeInspection> inspectOs(File file) async {
    WindowsPeInspection unavailable(String code)=>WindowsPeInspection(WindowsPeStatus.unavailable,diagnostic:code);
    if(!Platform.isWindows)return unavailable('platform');
    Process? process;
    try{
      final roots=Platform.environment.entries.where((e)=>e.key.toLowerCase()=='systemroot').toList();
      final systemRoot=roots.length==1?roots.single.value:null;
      if(systemRoot==null||!RegExp(r'^[A-Za-z]:\\[^\r\n]+$').hasMatch(systemRoot))return unavailable('system-root');
      final executable='$systemRoot\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';
      if(!await File(executable).exists()||
        await FileSystemEntity.type(file.path,followLinks:false)!=FileSystemEntityType.file)return unavailable('system-shell-or-file');
      // Windows native argument parsing can mangle the fixed multiline
      // command. Encode this compile-time script only as UTF-16LE per
      // Microsoft powershell.exe documentation. No caller code is encoded.
      final command=base64Encode([for(final unit in _script.codeUnits)...[unit&255,unit>>8]]);
      process=await Process.start(executable,
        ['-NoLogo','-NoProfile','-NonInteractive','-EncodedCommand',command],
        environment:{'AIVEXUS_CODER_VERIFIED_FILE':file.absolute.path},
        runInShell:false);
      final output=process.stdout.fold<List<int>>(<int>[],(all,chunk){
        if(all.length+chunk.length>8192)throw const FormatException('OS proof oversized');
        return all..addAll(chunk);
      });
      // Fixed script only emits small JSON; do not retain stderr from OS.
      final drained=process.stderr.drain<void>();
      final result=await Future.wait<Object?>([process.exitCode,output,drained.then<Object?>((_)=>null)])
        .timeout(const Duration(seconds:30));
      if(result[0]==3)return const WindowsPeInspection(WindowsPeStatus.osRejected);
      if(result[0]!=0)return unavailable('os-exit-${result[0]}');
      final data=jsonDecode(utf8.decode(result[1] as List<int>));
      if(data is! Map<String,dynamic>||
        data.keys.toSet().difference({'signer','product','description','productVersion',
          'major','minor','patch','build'}).isNotEmpty||data.length!=8)return unavailable('os-proof-schema');
      return WindowsPeInspection(WindowsPeStatus.verified,proof:WindowsPeProof(signer:data['signer'] as String,product:data['product'] as String,
        description:data['description'] as String,productVersion:data['productVersion'] as String,
        major:data['major'] as int,minor:data['minor'] as int,patch:data['patch'] as int,
        build:data['build'] as int));
    }catch(_){process?.kill();return unavailable('os-verifier-error');}
  }
}

/// Strict Windows host adapter: no trusted signer is supplied by default.
/// The configured SHA-256 pin must be approved independently, NOT learned
/// from the manifest, current unsigned app, or first downloaded package.
class CoderWindowsNativeUpdatePort implements CoderNativeUpdatePort,CoderPredecessorBoundLaunchPort {
  CoderWindowsNativeUpdatePort({required this.config,required this.privateStagingRoot,
    File? installedFile,Future<WindowsPeProof?> Function(File)? reader,
    WindowsUpdateInstallerPort? installer})
    :_installedFile=installedFile??File(Platform.resolvedExecutable),
    _reader=reader??WindowsPeProof.read,_installer=installer??WindowsUpdateInstaller(){
      if(config.platform!=CoderPlatform.windows)throw const FormatException('Windows config required');
    }
  final CoderPrivateFeedConfig config;
  final Directory privateStagingRoot;
  final File _installedFile;
  final Future<WindowsPeProof?> Function(File) _reader;
  final WindowsUpdateInstallerPort _installer;
  static const product='AIVEXUS AI Coder';
  static const target='196F552C-AD0D-42C5-9D10-3464E08E9C0B';
  static const appDescription='$product [AppId=$target]';
  // Inno version resources are fixed-width (60 chars); use the full
  // GUID in a short marker and ignore trailing ASCII padding only.
  static const setupDescription='AIVEXUS Coder Setup $target';
  ({String path,String digest,CoderNativeIdentity identity,
    CoderNativeIdentity predecessor})? _verified;

  static bool _sameTrustedIdentity(CoderNativeIdentity? actual,
      CoderNativeIdentity expected)=>actual!=null&&actual.osTrusted&&expected.osTrusted&&
    actual.target==expected.target&&actual.version==expected.version&&
    actual.build==expected.build&&actual.signerSha256==expected.signerSha256;

  Future<bool> _regular(File file)async=>
    await FileSystemEntity.type(file.path,followLinks:false)==FileSystemEntityType.file;
  Future<bool> _staged(File file)async{
    final root=privateStagingRoot.absolute;
    final parent=file.parent.absolute;
    return await _regular(file)&&
      parent.parent.path==root.path&&parent.uri.pathSegments.where((x)=>x.isNotEmpty).last.startsWith('public-candidate-')&&
      await root.resolveSymbolicLinks()==root.path&&
      await parent.resolveSymbolicLinks()==parent.path;
  }
  Future<CoderNativeIdentity?> _identity(File file,{required bool setup})async{
    try{
      if(!await _regular(file))return null;
      final proof=await _reader(file);
      if(proof==null||proof.signer!=config.signerSha256)return null;
      String text(String value)=>setup?value.replaceFirst(RegExp(r' +$'),''):value;
      if(text(proof.product)!=product||text(proof.description)!=(setup?setupDescription:appDescription))return null;
      final productVersion=text(proof.productVersion);
      final match=RegExp(r'^(\d{1,4})\.(\d{1,4})\.(\d{1,4})(?:-beta\.\d{1,4})?\+([1-9]\d{0,4})$')
        .firstMatch(productVersion);
      if(match==null||match.end!=productVersion.length)return null;
      final version=productVersion.substring(0,productVersion.lastIndexOf('+'));
      final build=int.parse(match.group(4)!);
      if(build>65535||proof.major!=int.parse(match.group(1)!)||
        proof.minor!=int.parse(match.group(2)!)||proof.patch!=int.parse(match.group(3)!)||
        proof.build!=build)return null;
      final name=setup?'AIVEXUS-AI-Coder-$version-x64-Setup.exe':'aivexus_ai_coder.exe';
      if(file.uri.pathSegments.last!=name)return null;
      return CoderNativeIdentity(target:target,version:version,build:build,
        signerSha256:proof.signer,osTrusted:true);
    }catch(_){return null;}
  }

  @override Future<CoderNativeIdentity?> installed()=>_identity(_installedFile,setup:false);

  @override Future<CoderNativeIdentity?> inspect(File exactFile) async{
    _verified=null;
    try{
      if(!await _staged(exactFile))return null;
      // Bind this one-use inspection to the current trusted predecessor. The
      // session passes its explicitly accepted predecessor to launchBound.
      // An inspect-time identity different from that acceptance cannot launch.
      final predecessor=await installed();
      if(predecessor==null)return null;
      final identity=await _identity(exactFile,setup:true);
      if(identity==null)return null;
      _verified=(path:exactFile.absolute.path,
        digest:(await sha256.bind(exactFile.openRead()).first).toString(),
        identity:identity,predecessor:predecessor);
      return identity;
    }catch(_){return null;}
  }

  // Windows must not accept a handoff without the coordinator's explicitly
  // accepted predecessor. Even an unbound attempt consumes the local receipt.
  @override Future<bool> launch(File exactFile) async {
    _verified=null;
    return false;
  }

  @override Future<bool> launchBound(File exactFile,{required CoderNativeIdentity predecessor}) async {
    final prior=_verified;_verified=null;
    if(prior==null||exactFile.absolute.path!=prior.path||
      !_sameTrustedIdentity(prior.predecessor,predecessor))return false;
    // Independently enforce the same monotonic version/build policy as the
    // coordinator. A signed identity alone is not permission to reinstall or
    // downgrade via the native port, even with an exact accepted predecessor.
    if(prior.identity.build<=predecessor.build||
      const VersionComparator().compare(prior.identity.version,predecessor.version)<0)return false;
    try{
      if(!await _staged(exactFile))return false;
      final again=await _identity(exactFile,setup:true);
      if(!_sameTrustedIdentity(again,prior.identity))return false;
      if((await sha256.bind(exactFile.openRead()).first).toString()!=prior.digest)return false;
      // Native setup verification and hashing can await after the session's
      // own predecessor check. Fail closed if the signed installed identity
      // changed or became unavailable during that window, before handoff.
      if(!_sameTrustedIdentity(await installed(),predecessor))return false;
      // This remains a path-based handoff, not an atomic OS file lease or an
      // installer-side predecessor lock. Do not commission production install
      // until those remaining races are closed and physically qualified.
      // Original launcher invokes normal installer UI/OS consent. It must not
      // close or restart an unrelated app or bypass Windows security.
      return await _installer.launch(exactFile.path);
    }catch(_){return false;}
  }
}
