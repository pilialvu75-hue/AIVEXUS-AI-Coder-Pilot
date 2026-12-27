import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:aivexus_ai_coder_maintenance/coder_private_update.dart';
import 'package:aivexus_ai_coder_maintenance/coder_private_http_feed.dart';
import 'package:aivexus_ai_coder_maintenance/coder_release_policy.dart';

void main(){
  for(final platform in CoderPlatform.values){
    group(platform.name,(){
      late Directory root;
      late CoderPrivateFeedConfig config;
      late CoderPrivateHttpFeed feed;
      late Uri asset;
      late String name;
      var requests=0,tokenCalls=0,closes=0;
      var status=200;
      String? type,encoding,token;
      late List<List<int>> chunks;
      var length=0;
      final seen=<Uri>[];
      setUp(() async{
        root=Directory(await (await Directory.systemTemp.createTemp('coder-http-fixture-')).resolveSymbolicLinks());
        config=CoderPrivateFeedConfig(origin:Uri.parse('https://owner.example.invalid'),
          platform:platform,signerSha256:'a'*64);
        name=platform==CoderPlatform.android?'app-release.apk':
          'AIVEXUS-AI-Coder-0.1.1-beta.1-x64-Setup.exe';
        asset=Uri.parse('${config.assetRoot}v0.1.1-beta.1+2/$name');
        requests=tokenCalls=closes=0;status=200;type='application/json';
        encoding=null;token='synthetic-owner-only-fixture';
        chunks=[utf8.encode('{}')];length=2;seen.clear();
        feed=CoderPrivateHttpFeed(config:config,privateStagingRoot:root,
          ownerToken:() async{tokenCalls++;return token;},
          get:(uri,headers) async{
            requests++;seen.add(uri);
            expect(headers[HttpHeaders.authorizationHeader],'Bearer synthetic-owner-only-fixture');
            expect(headers[HttpHeaders.acceptEncodingHeader],'identity');
            return CoderHttpResponse(status:status,contentType:type,
              contentLength:length,contentEncoding:encoding,
              body:Stream.fromIterable(chunks),close:(){closes++;});
          });
      });
      tearDown(() async {await root.delete(recursive:true);});

      test('explicit bounded manifest, no launch/no background auth',() async{
        expect(requests,0);expect(tokenCalls,0);
        expect(await feed.readManifest(config.manifestUri,maximumBytes:8192),'{}');
        expect(seen,[config.manifestUri]);expect(closes,1);
        for(final wrong in [Uri.parse('https://evil.invalid/beta.json'),
          config.manifestUri.replace(query:'leak=1'),asset]){
          await expectLater(feed.readManifest(wrong,maximumBytes:8192),throwsFormatException);
        }
        expect(tokenCalls,1);expect(requests,1);
        token=null;
        await expectLater(feed.readManifest(config.manifestUri,maximumBytes:8192),throwsFormatException);
        expect(requests,1);
      });

      test('auth failures, login HTML, redirects, encoding and oversize never accepted',() async{
        for(final code in [301,302,307,401,403,404,503]){
          status=code;
          await expectLater(feed.readManifest(config.manifestUri,maximumBytes:8192),throwsFormatException);
        }
        expect(requests,7);expect(closes,7);
        expect(seen.every((uri)=>uri==config.manifestUri),isTrue);
        status=200;type='text/html';
        await expectLater(feed.readManifest(config.manifestUri,maximumBytes:8192),throwsFormatException);
        type='application/json';encoding='gzip';
        await expectLater(feed.readManifest(config.manifestUri,maximumBytes:8192),throwsFormatException);
        encoding=null;length=2;chunks=[List.filled(8193,2)];
        await expectLater(feed.readManifest(config.manifestUri,maximumBytes:8192),throwsFormatException);
        length=2;chunks=[[255,255]];
        await expectLater(feed.readManifest(config.manifestUri,maximumBytes:8192),throwsFormatException);
        expect(closes,requests);
      });

      test('strict asset streaming into own directory without overwrite',() async{
        final preserved=File('${root.path}${Platform.pathSeparator}keep.txt');
        await preserved.writeAsString('not updater data');
        type='application/octet-stream';length=65536;
        chunks=[List.filled(32000,1),List.filled(33536,2)];
        final first=await feed.download(asset,exactName:name,maximumBytes:65536);
        final second=await feed.download(asset,exactName:name,maximumBytes:65536);
        expect(first.path,isNot(second.path));
        expect(first.parent.parent.path,root.path);
        expect(first.uri.pathSegments.last,name);
        final actual=await first.readAsBytes();
        expect(actual.length,65536);expect(actual.first,1);expect(actual.last,2);
        expect(await preserved.readAsString(),'not updater data');
        expect(seen,[asset,asset]);expect(closes,2);
        for(final wrong in [asset.replace(query:'x=1'),Uri.parse('https://evil.invalid/$name'),
          Uri.parse('${config.assetRoot}v0.1.1-beta.1+2/foreign.exe')]){
          await expectLater(feed.download(wrong,exactName:name,maximumBytes:65536),throwsFormatException);
        }
        expect(requests,2);expect(tokenCalls,2);
      });

      test('truncated/oversized and redirected binary leaves no candidate',() async{
        type='application/octet-stream';length=65536;
        for(final bytes in [List<int>.filled(65535,1),List<int>.filled(65537,1)]){
          chunks=[bytes];
          await expectLater(feed.download(asset,exactName:name,maximumBytes:65536),throwsFormatException);
          expect(await root.list().toList(),isEmpty);
        }
        status=302;chunks=[];
        await expectLater(feed.download(asset,exactName:name,maximumBytes:65536),throwsFormatException);
        expect(await root.list().toList(),isEmpty);
        expect(seen,[asset,asset,asset]);
        expect(closes,3);
      });
    });
  }
}
