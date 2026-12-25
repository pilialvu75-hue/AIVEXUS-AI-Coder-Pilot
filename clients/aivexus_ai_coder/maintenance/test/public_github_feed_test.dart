
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aivexus_ai_coder_maintenance/coder_public_github_feed.dart';
import 'package:aivexus_ai_coder_maintenance/coder_private_http_feed.dart';
import 'package:aivexus_ai_coder_maintenance/coder_private_update.dart';
import 'package:aivexus_ai_coder_maintenance/coder_release_policy.dart';
import 'package:aivexus_ai_coder_maintenance/coder_installed_version.dart';
import 'package:aivexus_ai_coder_maintenance/coder_maintenance_page.dart';
import 'package:aivexus_ai_coder_maintenance/coder_local_diagnostics.dart';

const installed=CoderInstalledVersion('0.1.0','1');
final signer='a'*64;
final commit='b'*40;
const api='https://api.github.com/repos/${CoderPrivateFeedConfig.repository}';

class Native implements CoderNativeUpdatePort{
  Native(this.config);
  final CoderPrivateFeedConfig config;
  bool signed=true;
  int launches=0;
  @override Future<CoderNativeIdentity?> installed()async=>CoderNativeIdentity(
    target:config.target,version:'0.1.0',build:1,signerSha256:signer,osTrusted:true);
  @override Future<CoderNativeIdentity?> inspect(File exactFile)async=>CoderNativeIdentity(
    target:config.target,version:'0.1.1-beta.1',build:2,signerSha256:signer,osTrusted:signed);
  @override Future<bool> launch(File exactFile)async{launches++;return true;}
}

class GitHubFixture{
  GitHubFixture(this.config);
  final CoderPrivateFeedConfig config;
  bool wrongRepo=false,draft=false,wrongTag=false,redirect=true,corrupt=false;
  int build=2,assetId=102,downloads=0,closes=0;
  String? redirectUrl;
  String? source;
  final seen=<Uri>[];
  String get version=>'0.1.1-beta.1';
  String get tag=>'v$version+$build';
  String get name=>config.platform==CoderPlatform.android?'app-release.apk':
    'AIVEXUS-AI-Coder-$version-x64-Setup.exe';
  String get manifestName=>'ai-coder-${config.platform.name}-beta.json';
  List<int> get bytes=>List.filled(65536,2);
  String get digest=>sha256.convert(bytes).toString();
  String get url=>'${config.assetRoot}$tag/$name';
  List<int> get manifest=>utf8.encode(jsonEncode({
    'schema':1,'repository':CoderPrivateFeedConfig.repository,
    'repository_id':CoderPublicGitHubFeed.repositoryId,'owner_id':CoderPublicGitHubFeed.ownerId,
    'target':config.target,'platform':config.platform.name,'release_id':90,
    'tag':tag,'asset_id':assetId,'source_commit':source??commit,
    'signer_sha256':signer,'version':version,'versionCode':build,'channel':'beta',
    'min_supported':'0.1.0','asset_url':url,'asset_name':name,
    'asset_size':bytes.length,'asset_sha256':digest,
  }));
  Map<String,Object> asset(int id,String file,List<int> data)=> {
    'id':id,'name':file,'state':'uploaded','size':data.length,
    'digest':'sha256:${sha256.convert(data)}','url':'$api/releases/assets/$id',
    'browser_download_url':'${config.assetRoot}$tag/$file',
  };
  CoderHttpResponse response(List<int> data,{String type='application/json',int status=200,String? location})=>
    CoderHttpResponse(status:status,contentType:type,contentLength:data.length,
      contentEncoding:null,location:location,body:Stream.value(data),close:(){closes++;});
  CoderHttpResponse json(Object item)=>response(utf8.encode(jsonEncode(item)));
  Future<CoderHttpResponse> get(Uri uri,Map<String,String> headers)async{
    seen.add(uri);
    expect(headers.containsKey(HttpHeaders.authorizationHeader),isFalse);
    expect(headers.containsKey(HttpHeaders.cookieHeader),isFalse);
    if(uri.toString()==api)return json({
      'id':wrongRepo?1:CoderPublicGitHubFeed.repositoryId,
      'full_name':CoderPrivateFeedConfig.repository,
      'owner':{'id':CoderPublicGitHubFeed.ownerId},
      'private':false,'visibility':'public','archived':false,'disabled':false,
    });
    if(uri==config.manifestUri)return json([{
      'id':90,'tag_name':tag,'draft':draft,'prerelease':true,
      'assets':[asset(101,manifestName,manifest),asset(assetId,name,bytes)],
    }]);
    if(uri.pathSegments.last==tag)return json({
      'ref':'refs/tags/$tag','object':{'type':'commit','sha':wrongTag?'c'*40:commit},
    });
    if(uri.toString()=='$api/releases/assets/101')return response(manifest,type:'application/octet-stream');
    if(uri.toString()=='$api/releases/assets/$assetId'){
      if(redirect)return response([],status:302,location:redirectUrl??
        'https://release-assets.githubusercontent.com/fixture?temporary=synthetic');
      downloads++;
      return response(corrupt?List.filled(65536,3):bytes,type:'application/octet-stream');
    }
    if(uri.host=='release-assets.githubusercontent.com'){
      downloads++;
      return response(corrupt?List.filled(65536,3):bytes,type:'application/octet-stream');
    }
    throw StateError('Unexpected fixture request');
  }
}

void main(){
  for(final platform in CoderPlatform.values){
    group(platform.name,(){
      late Directory root;
      late CoderPrivateFeedConfig config;
      late GitHubFixture fixture;
      late Native native;
      late CoderPrivateUpdateSession session;
      setUp(()async{
        root=Directory(await (await Directory.systemTemp.createTemp('public-coder-')).resolveSymbolicLinks());
        config=CoderPrivateFeedConfig.publicGithub(platform:platform,signerSha256:signer);
        fixture=GitHubFixture(config);native=Native(config);
        session=CoderPrivateUpdateSession(config:config,
          feed:CoderPublicGitHubFeed(config:config,privateStagingRoot:root,get:fixture.get),native:native);
      });
      tearDown(()async{await root.delete(recursive:true);});

      test('200 and approved CDN 302 use no credential, verify bytes and launch gate',()async{
        for(final redirect in [false,true]){
          fixture.redirect=redirect;
          expect(await session.check(installed),PrivateUpdateState.candidate);
          final receipt=session.candidate!;
          expect(await session.install(receipt,installed,confirmed:false),PrivateUpdateState.unavailable);
          expect(await session.install(receipt,installed,confirmed:true),PrivateUpdateState.launchRequested);
        }
        expect(fixture.downloads,2);expect(native.launches,2);
        expect(fixture.seen.any((u)=>u.host=='release-assets.githubusercontent.com'),isTrue);
        expect(fixture.closes,fixture.seen.length);
      });

      test('repo, draft, source and moved tag reject before installer',()async{
        fixture.wrongRepo=true;
        expect(await session.check(installed),isNot(PrivateUpdateState.candidate));
        fixture.wrongRepo=false;fixture.draft=true;
        expect(await session.check(installed),isNot(PrivateUpdateState.candidate));
        fixture.draft=false;fixture.wrongTag=true;
        expect(await session.check(installed),isNot(PrivateUpdateState.candidate));
        fixture.wrongTag=false;fixture.source='d'*40;
        expect(await session.check(installed),isNot(PrivateUpdateState.candidate));
        expect(fixture.downloads,0);expect(native.launches,0);
      });

      test('changed asset ID, foreign redirect, bad bytes and native unsigned denied',()async{
        expect(await session.check(installed),PrivateUpdateState.candidate);
        final original=session.candidate!;
        fixture.assetId=103;
        expect(await session.install(original,installed,confirmed:true),isNot(PrivateUpdateState.launchRequested));
        expect(fixture.downloads,0);
        Future<PrivateUpdateState> attempt()async{
          expect(await session.check(installed),PrivateUpdateState.candidate);
          return session.install(session.candidate!,installed,confirmed:true);
        }
        fixture.redirectUrl='https://evil.invalid/asset';
        expect(await attempt(),isNot(PrivateUpdateState.launchRequested));
        expect(fixture.seen.any((u)=>u.host=='evil.invalid'),isFalse);
        fixture.redirectUrl=null;fixture.corrupt=true;
        expect(await attempt(),isNot(PrivateUpdateState.launchRequested));
        expect(await root.list().toList(),isEmpty);
        fixture.corrupt=false;native.signed=false;
        expect(await attempt(),PrivateUpdateState.invalid);
        expect(native.launches,0);
      });

      test('rollback build cannot yield candidate',()async{
        fixture.build=1;
        expect(await session.check(installed),PrivateUpdateState.stale);
        expect(session.candidate,isNull);
      });

      testWidgets('Settings uses public feed explicitly; cancel does not download', (tester)async{
        await tester.pumpWidget(MaterialApp(home:CoderMaintenancePage(
          diagnostics:CoderLocalDiagnostics(),updateSession:session,
          readInstalledVersion:()async=>installed)));
        await tester.pumpAndSettle();
        expect(fixture.seen,isEmpty);
        await tester.tap(find.text('Controlla aggiornamenti'));
        final available=find.textContaining('Aggiornamento disponibile');
        for(var i=0;i<200&&available.evaluate().isEmpty;i++){
          await tester.pump(const Duration(milliseconds:20));
          await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:10)));
        }
        expect(available,findsOneWidget);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton,'Aggiorna'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Annulla'));
        await tester.pumpAndSettle();
        expect(fixture.downloads,0);expect(native.launches,0);
        expect(find.text('Versione installata: 0.1.0+1'),findsOneWidget);
      });
    });
  }
}
