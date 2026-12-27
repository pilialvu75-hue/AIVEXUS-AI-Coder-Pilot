import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aivexus_ai_coder_maintenance/coder_private_update.dart';
import 'package:aivexus_ai_coder_maintenance/coder_private_http_feed.dart';
import 'package:aivexus_ai_coder_maintenance/coder_installed_version.dart';
import 'package:aivexus_ai_coder_maintenance/coder_release_policy.dart';
import 'package:aivexus_ai_coder_maintenance/coder_local_diagnostics.dart';
import 'package:aivexus_ai_coder_maintenance/coder_maintenance_page.dart';

final signer='a'*64;
const installed=CoderInstalledVersion('0.1.0','1');
class Feed implements CoderPrivateFeed,CoderStagedCandidateLifecycle {
  Feed(this.config,this.file);
  final CoderPrivateFeedConfig config;
  final File file;
  int reads=0,downloads=0;
  bool unavailable=false;
  void Function()? onManifest;
  void Function()? onDownload;
  final finished=<bool>[];
  @override Future<void> finishCandidate(File candidate,{required bool keepForInstaller}) async{
    expect(candidate,file);
    finished.add(keepForInstaller);
  }
  Map<String,Object?> overrides={};
  @override Future<String> readManifest(Uri uri,{required int maximumBytes}) async{
    reads++;
    expect(uri,config.manifestUri);
    expect(maximumBytes,8192);
    if(unavailable)throw const FileSystemException('synthetic unavailable');
    onManifest?.call();
    return jsonEncode({
      'schema':1,'repository':CoderPrivateFeedConfig.repository,
      'platform':config.platform.name,'target':config.target,
      'source_commit':'b'*40,'signer_sha256':signer,
      'version':'0.1.1-beta.1','versionCode':2,'channel':'beta',
      'min_supported':'0.1.0',
      'asset_url':'${config.assetRoot}v0.1.1-beta.1+2/${file.uri.pathSegments.last}',
      'asset_name':file.uri.pathSegments.last,
      'asset_size':65536,'asset_sha256':sha256.convert(List.filled(65536,2)).toString(),
      ...overrides
    });
  }
  @override Future<File> download(Uri uri,{required String exactName,required int maximumBytes}) async{
    downloads++;
    expect(uri.toString(),'${config.assetRoot}v0.1.1-beta.1+2/$exactName');
    expect(maximumBytes,65536);
    onDownload?.call();
    return file;
  }
}
class Native implements CoderNativeUpdatePort {
  Native(this.config);
  final CoderPrivateFeedConfig config;
  int launches=0,inspections=0;
  String? wrongSigner,wrongTarget;
  bool trust=true,launchWorks=true,installedTrusted=true;
  String installedVersion='0.1.0';
  int installedBuild=1;
  @override Future<CoderNativeIdentity?> installed() async =>
    CoderNativeIdentity(target:config.target,version:installedVersion,build:installedBuild,
      signerSha256:signer,osTrusted:installedTrusted);
  @override Future<CoderNativeIdentity?> inspect(File exactFile) async {
    inspections++;
    return CoderNativeIdentity(target:wrongTarget??config.target,
      version:'0.1.1-beta.1',build:2,signerSha256:wrongSigner??signer,osTrusted:trust);
  }
  @override Future<bool> launch(File exactFile) async {
    launches++;
    return launchWorks;
  }
}

void main(){
  for(final platform in CoderPlatform.values){
    late Directory directory;
    late Feed feed;
    late Native native;
    late CoderPrivateUpdateSession session;
    setUp(() async{
      directory=Directory(await (await Directory.systemTemp.createTemp('coder-update-test-')).resolveSymbolicLinks());
      final config=CoderPrivateFeedConfig(origin:Uri.parse('https://owner.example.invalid'),
        platform:platform,signerSha256:signer);
      final file=File('${directory.path}/${platform==CoderPlatform.android
        ?'app-release.apk':'AIVEXUS-AI-Coder-0.1.1-beta.1-x64-Setup.exe'}');
      await file.writeAsBytes(List.filled(65536,2));
      feed=Feed(config,file);
      native=Native(config);
      session=CoderPrivateUpdateSession(config:config,feed:feed,native:native);
    });
    tearDown(() async {await directory.delete(recursive:true);});

    testWidgets('$platform Settings checks explicitly and asks before native installation', (tester) async{
      // Exercise the real transport/staging implementation through Settings;
      // only the network response and actual native package proof are fixtures.
      final http=CoderPrivateHttpFeed(config:feed.config,privateStagingRoot:directory,
        ownerToken:() async=>'synthetic-owner-only-fixture',
        get:(uri,headers) async{
          expect(headers[HttpHeaders.authorizationHeader],'Bearer synthetic-owner-only-fixture');
          if(uri==feed.config.manifestUri){
            final body=utf8.encode(await feed.readManifest(uri,maximumBytes:8192));
            return CoderHttpResponse(status:200,contentType:'application/json',
              contentLength:body.length,contentEncoding:null,body:Stream.value(body),close:(){});
          }
          final local=await feed.download(uri,exactName:feed.file.uri.pathSegments.last,
            maximumBytes:65536);
          return CoderHttpResponse(status:200,contentType:'application/octet-stream',
            contentLength:65536,contentEncoding:null,body:local.openRead(),close:(){});
        });
      final realSession=CoderPrivateUpdateSession(config:feed.config,feed:http,native:native);
      await tester.pumpWidget(MaterialApp(home:CoderMaintenancePage(
        diagnostics:CoderLocalDiagnostics(),updateSession:realSession,
        readInstalledVersion:() async=>installed)));
      await tester.pumpAndSettle();
      expect(feed.reads,0);
      await tester.tap(find.text('Controlla aggiornamenti'));
      final candidate=find.textContaining('Aggiornamento disponibile');
      for(var i=0;i<200 && candidate.evaluate().isEmpty;i++){
        await tester.pump(const Duration(milliseconds:20));
        await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:10)));
      }
      expect(candidate,findsOneWidget);
      await tester.pumpAndSettle();
      expect(feed.reads,1);
      expect(find.textContaining('Aggiornamento disponibile'),findsOneWidget);
      final update=find.widgetWithText(FilledButton,'Aggiorna');
      await tester.tap(update);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();
      expect(feed.downloads,0);
      expect(native.launches,0);
      await tester.tap(update);
      await tester.pumpAndSettle();
      // Dialog completion and UI continuations run on the fake clock but
      // file reads run on the real I/O loop. Alternate the two clocks; the
      // test waits for terminal state, not for a timing assumption.
      await tester.tap(find.text('Scarica e installa'));
      final terminal=find.textContaining('versione non ancora verificata');
      for(var i=0;i<200 && terminal.evaluate().isEmpty;i++){
        await tester.pump(const Duration(milliseconds:20));
        await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:10)));
      }
      expect(terminal,findsOneWidget);
      await tester.pumpAndSettle();
      expect(feed.downloads,1);
      expect(native.inspections,1);
      expect(native.launches,1);
      expect(find.textContaining('versione non ancora verificata'),findsOneWidget);
      expect(find.text('Versione installata: 0.1.0+1'),findsOneWidget);
    });

    test('$platform manifest result is withheld if predecessor changes during check',() async{
      feed.onManifest=(){native.installedBuild=2;};
      expect(await session.check(installed),PrivateUpdateState.unavailable);
      expect(session.candidate,isNull);
      expect(feed.downloads,0);
      expect(native.launches,0);

      native.installedBuild=1;
      feed.onManifest=(){native.installedTrusted=false;};
      expect(await session.check(installed),PrivateUpdateState.unavailable);
      expect(session.candidate,isNull);
      expect(feed.downloads,0);

      native.installedTrusted=true;
      feed.onManifest=null;
      expect(await session.check(installed),PrivateUpdateState.candidate);
      expect(session.candidate,isNotNull);
      expect(feed.reads,3);
      expect(native.launches,0);
      final receipt=session.candidate!;
      expect(await session.install(receipt,installed,confirmed:true),
        PrivateUpdateState.launchRequested);
      expect(feed.downloads,1);
      expect(native.inspections,1);
      expect(native.launches,1);
      expect(feed.finished,[true]);
      expect(session.candidate,isNull);
    });

    test('$platform offer cannot be reused with a different predecessor',() async{
      expect(await session.check(installed),PrivateUpdateState.candidate);
      final receipt=session.candidate!;
      native.installedVersion='0.1.2';
      native.installedBuild=3;
      expect(await session.install(receipt,const CoderInstalledVersion('0.1.2','3'),
        confirmed:true),PrivateUpdateState.unavailable);
      expect(session.candidate,isNull);
      expect(feed.downloads,0);
      expect(native.launches,0);
    });

    testWidgets('$platform Settings rejects changed installed identity during download', (tester) async{
      feed.onDownload=(){
        native.installedVersion='0.1.2';
        native.installedBuild=3;
      };
      await tester.pumpWidget(MaterialApp(home:CoderMaintenancePage(
        diagnostics:CoderLocalDiagnostics(),updateSession:session,
        readInstalledVersion:() async=>installed)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Controlla aggiornamenti'));
      await tester.pumpAndSettle();
      final update=find.widgetWithText(FilledButton,'Aggiorna');
      expect(update,findsOneWidget);
      await tester.tap(update);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Annulla'));
      await tester.pumpAndSettle();
      expect(feed.downloads,0);
      expect(session.candidate,isNotNull);
      await tester.tap(update);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scarica e installa'));
      final terminal=find.textContaining('Verifica o installazione non disponibile');
      for(var i=0;i<200 && terminal.evaluate().isEmpty;i++){
        await tester.pump(const Duration(milliseconds:20));
        await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:10)));
      }
      expect(terminal,findsOneWidget);
      await tester.pumpAndSettle();
      expect(feed.downloads,1);
      expect(native.inspections,1);
      expect(native.launches,0);
      expect(feed.finished,[false]);
      expect(session.candidate,isNull);
      expect(update,findsNothing);
      expect(find.text('Versione installata: 0.1.0+1'),findsOneWidget);
    });

    test('$platform wrong repo/platform/signer/path and stale build rejected',() async{
      for(final entry in <String,Object?>{
        'repository':'other/repo','target':'wrong-app','platform':'foreign',
        'signer_sha256':'c'*64,'asset_url':'https://github.com/x/y.zip',
        'asset_sha256':'invalid','asset_size':0,'channel':'stable',
      }.entries){
        feed.overrides={entry.key:entry.value};
        expect(await session.check(installed),PrivateUpdateState.invalid);
        expect(session.candidate,isNull);
      }
      feed.overrides={'versionCode':1,
        'asset_url':'${feed.config.assetRoot}v0.1.1-beta.1+1/${feed.file.uri.pathSegments.last}'};
      expect(await session.check(installed),PrivateUpdateState.stale);
      expect(feed.downloads,0);
      native.installedTrusted=false;
      expect(await session.check(installed),PrivateUpdateState.unavailable);
      expect(native.launches,0);
    });

    test('$platform bad bytes, wrong native signer/identity, untrusted or refused launch',() async{
      Future<PrivateUpdateState> attempt() async{
        expect(await session.check(installed),PrivateUpdateState.candidate);
        return session.install(session.candidate!,installed,confirmed:true);
      }
      await feed.file.writeAsBytes(List.filled(65536,3));
      expect(await attempt(),PrivateUpdateState.invalid);
      expect(native.inspections,0);
      await feed.file.writeAsBytes(List.filled(65536,2));
      native.wrongSigner='c'*64;
      expect(await attempt(),PrivateUpdateState.invalid);
      native.wrongSigner=null;native.wrongTarget='another-app';
      expect(await attempt(),PrivateUpdateState.invalid);
      native.wrongTarget=null;native.trust=false;
      expect(await attempt(),PrivateUpdateState.invalid);
      expect(native.launches,0);
      native.trust=true;native.launchWorks=false;
      expect(await attempt(),PrivateUpdateState.unavailable);
      expect(session.candidate,isNull);
      expect(native.launches,1);
      feed.unavailable=true;
      expect(await session.check(installed),PrivateUpdateState.unavailable);
    });
  }
}
