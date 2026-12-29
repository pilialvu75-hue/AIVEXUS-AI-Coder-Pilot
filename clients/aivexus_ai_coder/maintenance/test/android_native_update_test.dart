import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aivexus_ai_coder_maintenance/coder_android_native_update.dart';
import 'package:aivexus_ai_coder_maintenance/coder_private_update.dart';
import 'package:aivexus_ai_coder_maintenance/coder_release_policy.dart';
import 'package:aivexus_ai_coder_maintenance/coder_installed_version.dart';
import 'package:aivexus_ai_coder_maintenance/coder_maintenance_page.dart';
import 'package:aivexus_ai_coder_maintenance/coder_local_diagnostics.dart';

class NoFeed implements CoderPrivateFeed{
  int reads=0;
  @override Future<String> readManifest(Uri exactUri,{required int maximumBytes})async{
    reads++;throw StateError('Unverified Android baseline must not check');
  }
  @override Future<File> download(Uri exactUri,{required String exactName,
    required int maximumBytes})async=>throw StateError('Not used');
}

// The session exercises the production lifecycle contract; fake transport
// records the retention decision rather than altering real files.
class LifecycleFeed implements CoderPrivateFeed,CoderStagedCandidateLifecycle{
  LifecycleFeed(this.config,this.apk,this.bytes);
  final CoderPrivateFeedConfig config;
  final File apk;
  final List<int> bytes;
  final retention=<bool>[];
  @override Future<String> readManifest(Uri exactUri,{required int maximumBytes})async=>jsonEncode({
    'schema':1,'repository':CoderPrivateFeedConfig.repository,
    'platform':'android','target':config.target,
    'source_commit':'c'*40,'signer_sha256':config.signerSha256,
    'version':'0.1.1-beta.1','versionCode':2,'channel':'beta','min_supported':'0.1.0',
    'asset_url':'${config.assetRoot}v0.1.1-beta.1+2/app-release.apk',
    'asset_name':'app-release.apk','asset_size':bytes.length,
    'asset_sha256':sha256.convert(bytes).toString(),
  });
  @override Future<File> download(Uri exactUri,{required String exactName,
    required int maximumBytes})async=>apk;
  @override Future<void> finishCandidate(File candidate,{required bool keepForInstaller})async{
    expect(candidate.path,apk.path);
    retention.add(keepForInstaller);
  }
}

void main(){
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel=MethodChannel('dev.aivexus.aivexus_ai_coder/update');
  final messenger=TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final signer='a'*64;
  late Directory root;
  late File apk;
  late CoderPrivateFeedConfig config;
  late CoderAndroidNativeUpdatePort port;
  Map<String,dynamic>? appProof,candidateProof;
  final launches=<Map<dynamic,dynamic>>[];
  bool launchAllowed=true;
  String? uncertainLaunch;
  const nonce='12345678-1234-1234-1234-123456789abc';
  var verifyCalls=0;
  int? changeInstalledOnVerify;
  CoderNativeIdentity accepted()=>CoderNativeIdentity(target:CoderAndroidNativeUpdatePort.target,
    version:'0.1.0',build:1,signerSha256:signer,osTrusted:true);
  String nonceFor(int sequence)=>'12345678-1234-1234-1234-${sequence.toString().padLeft(12,'0')}';

  Map<String,dynamic> proof({bool candidate=false,String? fingerprint,
    String? package,String? version,int? build,bool split=false})=>{
    'packageName':package??CoderAndroidNativeUpdatePort.target,
    'signatureSha256':fingerprint??signer,
    'versionName':version??(candidate?'0.1.1-beta.1':'0.1.0'),
    'versionCode':build??(candidate?2:1),
    if(candidate)...{'valid':true,'hasSplitConfig':split,
      'sizeBytes':3,'fileSha256':sha256.convert([4,5,6]).toString(),'nonce':nonce},
  };

  setUp(()async{
    root=Directory(await (await Directory.systemTemp.createTemp('coder-android-gate-')).resolveSymbolicLinks());
    final stage=await root.createTemp('public-candidate-');
    apk=File('${stage.path}${Platform.pathSeparator}app-release.apk');
    await apk.writeAsBytes([4,5,6]);
    config=CoderPrivateFeedConfig.publicGithub(platform:CoderPlatform.android,signerSha256:signer);
    port=CoderAndroidNativeUpdatePort(config:config,privateStagingRoot:root,channel:channel);
    appProof=proof();candidateProof=proof(candidate:true);launches.clear();launchAllowed=true;uncertainLaunch=null;verifyCalls=0;changeInstalledOnVerify=null;
    messenger.setMockMethodCallHandler(channel,(call)async{
      switch(call.method){
        case 'stagingRoot':return root.path;
        case 'getInstallDiagnostics':return appProof;
        case 'verifyApk':
          verifyCalls++;
          final candidate=candidateProof;
          final current=appProof;
          if(changeInstalledOnVerify==verifyCalls){
            appProof=proof(version:'0.1.1',build:2);
          }
          return candidate==null||current==null?null:{
            'predecessorVersionName':current['versionName'],
            'predecessorVersionCode':current['versionCode'],
            'predecessorSignerSha256':current['signatureSha256'],
            ...candidate,if(candidate['nonce']==nonce)'nonce':nonceFor(verifyCalls)};
        case 'openApkInstaller':
          launches.add(Map<dynamic,dynamic>.from(call.arguments as Map));
          if(uncertainLaunch=='exception')throw PlatformException(code:'handoff-reply-lost');
          if(uncertainLaunch=='null')return null;
          return launchAllowed;
      }
      throw PlatformException(code:'unexpected');
    });
  });
  tearDown(()async{
    messenger.setMockMethodCallHandler(channel,null);
    await root.delete(recursive:true);
  });

  test('synthetic protocol only: exact digest/version and one proof consumption',()async{
    expect((await CoderAndroidNativeUpdatePort.stagingRoot(channel:channel))?.path,root.path);
    expect((await port.installed())?.version,'0.1.0');
    expect(await port.launch(apk),isFalse);
    expect((await port.inspect(apk))?.version,'0.1.1-beta.1');
    expect(await port.launchBound(apk,predecessor:accepted()),isTrue);
    expect(await port.launchBound(apk,predecessor:accepted()),isFalse);
    expect(launches.single,{'apkPath':apk.absolute.path,'fileSha256':sha256.convert([4,5,6]).toString(),
      'signerSha256':signer,'versionName':'0.1.1-beta.1','versionCode':2,'nonce':nonceFor(2),
      'predecessorVersionName':'0.1.0','predecessorVersionCode':1,'predecessorSignerSha256':signer});
  });
  test('missing, wrong signer, package, split, equal and downgraded APKs fail closed',()async{
    for(final value in <Map<String,dynamic>?>[
      null,proof(candidate:true,fingerprint:'b'*64),
      proof(candidate:true,package:'dev.aivexus.other'),
      proof(candidate:true,split:true),proof(candidate:true,build:1),
      proof(candidate:true,build:0),proof(candidate:true,version:'not-a-version'),
      proof(candidate:true,version:'0.0.9',build:9),
      {...proof(candidate:true),'valid':false},
      {...proof(candidate:true),'fileSha256':'b'*64},
      {...proof(candidate:true),'sizeBytes':7},
      {...proof(candidate:true),'nonce':'invalid'},
      proof(candidate:true,build:2100000001),
      {...proof(candidate:true),'predecessorVersionCode':999},
      {...proof(candidate:true),'predecessorSignerSha256':'b'*64},
      {...proof(candidate:true),'predecessorVersionName':null},
    ]){
      candidateProof=value;
      expect(await port.inspect(apk),isNull);
      expect(await port.launchBound(apk,predecessor:accepted()),isFalse);
    }
    candidateProof=proof(candidate:true);appProof=null;
    expect(await port.installed(),isNull);
    expect(await port.inspect(apk),isNull);
    expect(launches,isEmpty);
  });
  test('changed bytes/identity, foreign path and denied installer cannot replay',()async{
    expect(await port.inspect(apk),isNotNull);
    await apk.writeAsBytes([9,9,9]);
    expect(await port.launchBound(apk,predecessor:accepted()),isFalse);
    await apk.writeAsBytes([4,5,6]);
    expect(await port.inspect(apk),isNotNull);
    candidateProof=proof(candidate:true,build:3);
    expect(await port.launchBound(apk,predecessor:accepted()),isFalse);
    candidateProof=proof(candidate:true);
    final outside=File('${root.path}${Platform.pathSeparator}app-release.apk');
    await outside.writeAsBytes([4,5,6]);
    expect(await port.inspect(outside),isNull);
    expect(launches,isEmpty);
    expect(await port.inspect(apk),isNotNull);
    launchAllowed=false;
    expect(await port.launchBound(apk,predecessor:accepted()),isFalse);
    expect(await port.launchBound(apk,predecessor:accepted()),isFalse);
    expect(launches,hasLength(1));
  });
  test('stale predecessor changes during second verify; no open and local receipt consumed',()async{
    candidateProof=proof(candidate:true,version:'0.1.2',build:3);
    expect(await port.inspect(apk),isNotNull);
    changeInstalledOnVerify=2;
    expect(await port.launchBound(apk,predecessor:accepted()),isFalse);
    expect(verifyCalls,2);
    expect(launches,isEmpty);
    appProof=proof();
    expect(await port.launchBound(apk,predecessor:accepted()),isFalse);
    expect(verifyCalls,2);
  });
  test('unbound and mismatched accepted predecessor consume receipt',()async{
    expect(await port.inspect(apk),isNotNull);
    expect(await port.launch(apk),isFalse);
    expect(await port.launchBound(apk,predecessor:accepted()),isFalse);
    expect(verifyCalls,1);
    expect(await port.inspect(apk),isNotNull);
    final wrong=CoderNativeIdentity(target:CoderAndroidNativeUpdatePort.target,
      version:'0.1.0',build:2,signerSha256:signer,osTrusted:true);
    expect(await port.launchBound(apk,predecessor:wrong),isFalse);
    expect(await port.launchBound(apk,predecessor:accepted()),isFalse);
    expect(verifyCalls,2);
    expect(launches,isEmpty);
  });
  test('explicit refusal retires staging; lost or null handoff keeps it without success',()async{
    final bytes=List<int>.filled(65536,6);
    await apk.writeAsBytes(bytes);
    candidateProof={...proof(candidate:true),'sizeBytes':bytes.length,
      'fileSha256':sha256.convert(bytes).toString()};
    final feed=LifecycleFeed(config,apk,bytes);
    final session=CoderPrivateUpdateSession(config:config,feed:feed,native:port);
    const installed=CoderInstalledVersion('0.1.0','1');
    launchAllowed=false;
    for(final mode in <String?>[null,'null','exception']){
      uncertainLaunch=mode;
      expect(await session.check(installed),PrivateUpdateState.candidate);
      expect(await session.install(session.candidate!,installed,confirmed:true),
        PrivateUpdateState.unavailable);
      expect(session.candidate,isNull);
      expect(await port.launchBound(apk,predecessor:accepted()),isFalse);
    }
    expect(feed.retention,[false,true,true]);
    expect(launches,hasLength(3));
  });
  testWidgets('Settings with unverified Android signer never reads the feed',(tester)async{
    appProof=proof(fingerprint:'b'*64);
    final feed=NoFeed();
    final session=CoderPrivateUpdateSession(config:config,feed:feed,native:port);
    await tester.pumpWidget(MaterialApp(home:CoderMaintenancePage(
      diagnostics:CoderLocalDiagnostics(),updateSession:session,
      readInstalledVersion:()async=>const CoderInstalledVersion('0.1.0','1'))));
    await tester.pumpAndSettle();
    final unavailable=find.textContaining('Firma o identità della versione installata non verificabile');
    for(var i=0;i<200&&unavailable.evaluate().isEmpty;i++){
      await tester.pump(const Duration(milliseconds:20));
      await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:10)));
    }
    expect(unavailable,findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton,'Controlla aggiornamenti')).onPressed,isNull);
    expect(feed.reads,0);
    expect(launches,isEmpty);
  });
}
