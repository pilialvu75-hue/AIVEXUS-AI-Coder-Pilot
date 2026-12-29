
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aivexus_original_updater/aivexus_original_updater.dart';
import 'package:aivexus_ai_coder_maintenance/coder_windows_native_update.dart';
import 'package:aivexus_ai_coder_maintenance/coder_private_update.dart';
import 'package:aivexus_ai_coder_maintenance/coder_release_policy.dart';
import 'package:aivexus_ai_coder_maintenance/coder_installed_version.dart';
import 'package:aivexus_ai_coder_maintenance/coder_maintenance_page.dart';
import 'package:aivexus_ai_coder_maintenance/coder_local_diagnostics.dart';

final signer='a'*64;
class Launcher implements WindowsUpdateInstallerPort{
  int launches=0;
  @override Future<String> download({required String url,required String fileName,
    required String finalPath,required String partialPath,required int expectedSizeBytes,
    required String expectedSha256,required void Function(int,int) onProgress}) async{
      throw StateError('Not used');
  }
  @override Future<WindowsInstallerVerification> verify({required String filePath,
    required int expectedSizeBytes,required String expectedSha256})async{
      throw StateError('Not used');
  }
  @override Future<bool> launch(String filePath)async{launches++;return true;}
}
class NoFeed implements CoderPrivateFeed{
  int reads=0;
  @override Future<String> readManifest(Uri exactUri,{required int maximumBytes})async{
    reads++;throw StateError('Unsigned installed app must not check');
  }
  @override Future<File> download(Uri exactUri,{required String exactName,
    required int maximumBytes})async=>throw StateError('Not used');
}
class LocalReceiptFeed implements CoderPrivateFeed,CoderStagedCandidateLifecycle {
  LocalReceiptFeed(this.config,this.file);
  final CoderPrivateFeedConfig config;
  final File file;
  final finished=<bool>[];
  int downloads=0;
  @override Future<String> readManifest(Uri exactUri,{required int maximumBytes})async{
    expect(exactUri,config.manifestUri);
    expect(maximumBytes,8192);
    final bytes=await file.readAsBytes();
    return jsonEncode({
      'schema':1,'repository':CoderPrivateFeedConfig.repository,
      'target':config.target,'platform':config.platform.name,
      'source_commit':'b'*40,'signer_sha256':signer,
      'version':'0.1.1-beta.1','versionCode':2,'channel':'beta',
      'min_supported':'0.1.0',
      'asset_url':'${config.assetRoot}v0.1.1-beta.1+2/${file.uri.pathSegments.last}',
      'asset_name':file.uri.pathSegments.last,
      'asset_size':bytes.length,'asset_sha256':sha256.convert(bytes).toString(),
    });
  }
  @override Future<File> download(Uri exactUri,{required String exactName,
    required int maximumBytes})async{
    expect(exactName,file.uri.pathSegments.last);
    expect(exactUri.toString(),'${config.assetRoot}v0.1.1-beta.1+2/$exactName');
    expect(maximumBytes,await file.length());
    downloads++;
    return file;
  }
  @override Future<void> finishCandidate(File candidate,{required bool keepForInstaller})async{
    expect(candidate,file);
    finished.add(keepForInstaller);
  }
}
WindowsPeProof proof({bool setup=false,String? fingerprint,String? desc,
    String? productVersion,int? build})=>WindowsPeProof(
  signer:fingerprint??signer,product:CoderWindowsNativeUpdatePort.product,
  description:desc??(setup?CoderWindowsNativeUpdatePort.setupDescription:CoderWindowsNativeUpdatePort.appDescription),
  productVersion:productVersion??(setup?'0.1.1-beta.1+2':'0.1.0+1'),
  major:0,minor:1,patch:setup?1:0,build:build??(setup?2:1));

void main(){
  late Directory root;
  late File app,setup;
  late CoderPrivateFeedConfig config;
  late Launcher launcher;
  late CoderWindowsNativeUpdatePort port;
  WindowsPeProof? appProof,setupProof;
  final accepted=CoderNativeIdentity(target:CoderWindowsNativeUpdatePort.target,
    version:'0.1.0',build:1,signerSha256:signer,osTrusted:true);
  setUp(()async{
    root=Directory(await (await Directory.systemTemp.createTemp('coder-win-gate-')).resolveSymbolicLinks());
    app=File('${root.path}${Platform.pathSeparator}aivexus_ai_coder.exe');
    await app.writeAsBytes([1,2,3]);
    final stage=await root.createTemp('public-candidate-');
    setup=File('${stage.path}${Platform.pathSeparator}AIVEXUS-AI-Coder-0.1.1-beta.1-x64-Setup.exe');
    await setup.writeAsBytes([4,5,6]);
    config=CoderPrivateFeedConfig.publicGithub(platform:CoderPlatform.windows,signerSha256:signer);
    launcher=Launcher();appProof=proof();setupProof=proof(setup:true);
    port=CoderWindowsNativeUpdatePort(config:config,privateStagingRoot:root,
      installedFile:app,reader:(file)async=>file.path==app.path?appProof:setupProof,
      installer:launcher);
  });
  tearDown(()async{await root.delete(recursive:true);});

  test('synthetic valid signature + exact signed PE identity and explicit launch',()async{
    final installed=await port.installed();
    expect(installed?.version,'0.1.0');
    expect(installed?.build,1);
    expect(await port.launchBound(setup,predecessor:accepted),isFalse);
    // Inno pads fixed-width PE text fields; the full identity remains exact.
    setupProof=WindowsPeProof(signer:signer,product:'AIVEXUS AI Coder   ',
      description:'${CoderWindowsNativeUpdatePort.setupDescription}  ',
      productVersion:'0.1.1-beta.1+2   ',major:0,minor:1,patch:1,build:2);
    final candidate=await port.inspect(setup);
    expect(candidate?.version,'0.1.1-beta.1');
    expect(candidate?.build,2);
    expect(candidate?.target,CoderWindowsNativeUpdatePort.target);
    expect(await port.launchBound(setup,predecessor:accepted),isTrue);
    expect(await port.launchBound(setup,predecessor:accepted),isFalse);
    expect(launcher.launches,1);
  });

  test('unsigned, wrong pin, signed unrelated marker and mismatched native version fail closed',()async{
    for(final value in <WindowsPeProof?>[
      null,proof(setup:true,fingerprint:'b'*64),
      proof(setup:true,desc:'Other product'),
      proof(setup:true,desc:CoderWindowsNativeUpdatePort.setupDescription.substring(0,40)),
      proof(setup:true,productVersion:'0.1.1-beta.1+3'),
      proof(setup:true,build:3)
    ]){
      setupProof=value;
      expect(await port.inspect(setup),isNull);
      expect(await port.launchBound(setup,predecessor:accepted),isFalse);
    }
    appProof=null;
    expect(await port.installed(),isNull);
    expect(launcher.launches,0);
  });

  test('recheck rejects changed file and changed signer before installer handoff',()async{
    expect(await port.inspect(setup),isNotNull);
    await setup.writeAsBytes([9,9,9]);
    expect(await port.launchBound(setup,predecessor:accepted),isFalse);
    expect(await port.inspect(setup),isNotNull);
    setupProof=proof(setup:true,fingerprint:'c'*64);
    expect(await port.launchBound(setup,predecessor:accepted),isFalse);
    final outside=File('${root.path}${Platform.pathSeparator}${setup.uri.pathSegments.last}');
    await outside.writeAsBytes([4,5,6]);
    setupProof=proof(setup:true);
    expect(await port.inspect(outside),isNull);
    expect(launcher.launches,0);
  });

  test('session dispatches bound launch for unchanged accepted predecessor',()async{
    await setup.writeAsBytes(List<int>.filled(65536,2));
    final feed=LocalReceiptFeed(config,setup);
    final session=CoderPrivateUpdateSession(config:config,feed:feed,native:port);
    const current=CoderInstalledVersion('0.1.0','1');
    expect(await session.check(current),PrivateUpdateState.candidate);
    final receipt=session.candidate!;
    expect(await session.install(receipt,current,confirmed:true),PrivateUpdateState.launchRequested);
    expect(launcher.launches,1);
    expect(feed.finished,<bool>[true]);
    expect(session.candidate,isNull);
    expect(await port.launchBound(setup,predecessor:accepted),isFalse);
  });

  test('Windows unbound launch refuses and consumes inspection receipt',()async{
    expect(await port.inspect(setup),isNotNull);
    expect(await port.launch(setup),isFalse);
    expect(await port.launchBound(setup,predecessor:accepted),isFalse);
    expect(launcher.launches,0);
  });

  test('accepted predecessor differs from inspection-time identity despite ABA observations',()async{
    await setup.writeAsBytes(List<int>.filled(65536,2));
    final newer=WindowsPeProof(signer:signer,
      product:CoderWindowsNativeUpdatePort.product,
      description:CoderWindowsNativeUpdatePort.appDescription,
      productVersion:'0.1.2+3',major:0,minor:1,patch:2,build:3);
    var appReads=0;
    port=CoderWindowsNativeUpdatePort(config:config,privateStagingRoot:root,
      installedFile:app,reader:(file)async{
        if(file.path!=app.path)return setupProof;
        appReads++;
        // Offer check + install start see A. Inspect sees B. Coordinator's
        // final accepted predecessor is A. V1 would see B again at native launch.
        return appReads==4||appReads>=6?newer:appProof;
      },installer:launcher);
    final feed=LocalReceiptFeed(config,setup);
    final session=CoderPrivateUpdateSession(config:config,feed:feed,native:port);
    const current=CoderInstalledVersion('0.1.0','1');
    expect(await session.check(current),PrivateUpdateState.candidate);
    final receipt=session.candidate!;
    expect(await session.install(receipt,current,confirmed:true),PrivateUpdateState.unavailable);
    expect(appReads,5); // refuses before the native await, not a coincidentally fresh B.
    expect(launcher.launches,0);
    expect(feed.finished,<bool>[false]);
    expect(session.candidate,isNull);
    expect(await port.launchBound(setup,predecessor:accepted),isFalse);
  });

  test('native bound launch independently refuses signed equal or older updates',()async{
    // Bypass the coordinator in this isolated port fixture; the OS proof is
    // synthetic, but the actual port must require a monotonic update itself.
    const rejected=<(String,int,int)>[
      ('0.1.1-beta.1',2,1), // exact reinstall
      ('0.1.0',2,0), // newer semantic version, equal build
      ('0.1.0',3,0), // newer semantic version, lower candidate build
      ('0.1.2',1,2), // newer build, older candidate semantic version
      ('0.1.1',1,1), // stable predecessor, older prerelease candidate
    ];
    for(final (version,build,patch) in rejected){
      appProof=WindowsPeProof(signer:signer,
        product:CoderWindowsNativeUpdatePort.product,
        description:CoderWindowsNativeUpdatePort.appDescription,
        productVersion:'$version+$build',major:0,minor:1,patch:patch,build:build);
      final predecessor=await port.installed();
      expect(predecessor,isNotNull);
      expect(await port.inspect(setup),isNotNull); // identity, not launch authorization
      expect(await port.launchBound(setup,predecessor:predecessor!),isFalse);
      expect(await port.launchBound(setup,predecessor:predecessor),isFalse);
      expect(launcher.launches,0);
    }
    appProof=proof();
    expect(await port.inspect(setup),isNotNull);
    expect(await port.launchBound(setup,predecessor:accepted),isTrue);
    expect(launcher.launches,1);
  });

  test('native recheck refuses a predecessor that loses trust after inspection',()async{
    expect(await port.inspect(setup),isNotNull);
    appProof=null;
    expect(await port.launchBound(setup,predecessor:accepted),isFalse);
    appProof=proof();
    expect(await port.launchBound(setup,predecessor:accepted),isFalse); // One-use receipt was consumed.
    expect(launcher.launches,0);
  });

  test('session refuses trusted newer predecessor during awaited native verification',()async{
    await setup.writeAsBytes(List<int>.filled(65536,2));
    final entered=Completer<void>();
    final resume=Completer<void>();
    var setupReads=0;
    port=CoderWindowsNativeUpdatePort(config:config,privateStagingRoot:root,
      installedFile:app,reader:(file)async{
        if(file.path==app.path)return appProof;
        if(++setupReads==2){
          entered.complete();
          await resume.future;
        }
        return setupProof;
      },installer:launcher);
    final feed=LocalReceiptFeed(config,setup);
    final session=CoderPrivateUpdateSession(config:config,feed:feed,native:port);
    const current=CoderInstalledVersion('0.1.0','1');
    expect(await session.check(current),PrivateUpdateState.candidate);
    final receipt=session.candidate!;
    final result=session.install(receipt,current,confirmed:true);
    // The coordinator already verified the predecessor and the Setup once;
    // suspend the second OS verification in the actual Windows launch port.
    await entered.future.timeout(const Duration(seconds:5));
    appProof=WindowsPeProof(signer:signer,
      product:CoderWindowsNativeUpdatePort.product,
      description:CoderWindowsNativeUpdatePort.appDescription,
      productVersion:'0.1.2+3',major:0,minor:1,patch:2,build:3);
    resume.complete();
    expect(await result,PrivateUpdateState.unavailable);
    expect((await port.installed())?.version,'0.1.2');
    expect(session.candidate,isNull);
    expect(launcher.launches,0);
    expect(feed.downloads,1);
    expect(feed.finished,<bool>[false]);
    expect(await session.install(receipt,current,confirmed:true),PrivateUpdateState.unavailable);
    expect(launcher.launches,0);
  });

  testWidgets('Settings with unsigned installed proof is unavailable and never contacts public feed',(tester)async{
    appProof=null;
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
    expect(launcher.launches,0);
  });

  final qaSetup=Platform.environment['AIVEXUS_CODER_QA_SETUP'];
  final qaApp=Platform.environment['AIVEXUS_CODER_QA_APP'];
  test('real Windows OS rejects actual unsigned Setup and app built in CI',()async{
    final files=[File(qaSetup!),File(qaApp!)];
    for(final file in files){
      expect(await file.exists(),isTrue);
      final result=await WindowsPeProof.inspectOs(file);
      expect(result.status,WindowsPeStatus.osRejected,reason:result.diagnostic);
      expect(result.proof,isNull);
    }
  },skip:!Platform.isWindows||qaSetup==null||qaApp==null);
}
