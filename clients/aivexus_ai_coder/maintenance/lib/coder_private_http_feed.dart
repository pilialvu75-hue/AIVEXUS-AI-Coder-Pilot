import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'coder_private_update.dart';
import 'coder_release_policy.dart';

/// Small transport seam for deterministic stream tests. The default below is
/// real Dart HTTPS, with OS TLS validation and redirects/compression disabled.
/// Only a commissioned host may construct the feed with owner-scoped auth.
class CoderHttpResponse {
  CoderHttpResponse({required this.status,required this.contentType,
    required this.contentLength,required this.contentEncoding,
    required this.body,required this.close,this.location});
  final int status,contentLength;
  final String? contentType,contentEncoding,location;
  final Stream<List<int>> body;
  final void Function() close;
}
typedef CoderHttpGet = Future<CoderHttpResponse> Function(Uri uri,
    Map<String,String> headers);

Future<CoderHttpResponse> coderHttpsGet(Uri uri,Map<String,String> headers) async{
  final client=HttpClient()..autoUncompress=false
    ..connectionTimeout=const Duration(seconds:15);
  try{
    final request=await client.getUrl(uri).timeout(const Duration(seconds:15));
    request.followRedirects=false;
    headers.forEach((key,value)=>request.headers.set(key,value));
    final response=await request.close().timeout(const Duration(seconds:20));
    return CoderHttpResponse(status:response.statusCode,
      contentType:response.headers.value(HttpHeaders.contentTypeHeader),
      contentLength:response.contentLength,
      contentEncoding:response.headers.value(HttpHeaders.contentEncodingHeader),
      location:response.headers.value(HttpHeaders.locationHeader),
      body:response,close:()=>client.close(force:true));
  }catch(_){
    client.close(force:true);
    rethrow;
  }
}

/// Direct HTTPS transport only, never Browser cookies, GitHub/other app keys
/// or public QA artifacts. No default credential resolver or production URL.
/// The host must provide a short-lived AI Coder-specific owner token and an
/// existing protected, app-private (ACL verified by host) staging directory.
class CoderPrivateHttpFeed implements CoderPrivateFeed {
  CoderPrivateHttpFeed({required this.config,required this.ownerToken,
    required this.privateStagingRoot,CoderHttpGet? get})
    :_get=get??coderHttpsGet {
      if(config.usesPublicGithub) throw const FormatException('Private feed configuration required');
    }

  final CoderPrivateFeedConfig config;
  final Future<String?> Function() ownerToken;
  final Directory privateStagingRoot;
  final CoderHttpGet _get;
  static const _manifestLimit=8192;
  static const _maxAsset=2000000000;
  static const _idle=Duration(seconds:20);
  static const _whole=Duration(minutes:15);

  bool _exact(RegExp pattern,String text)=>
    pattern.firstMatch(text)?.end==text.length;
  bool _sameOrigin(Uri uri)=>uri.scheme=='https'&&
    uri.origin==config.origin.origin&&uri.userInfo.isEmpty&&
    !uri.hasQuery&&!uri.hasFragment;
  bool _asset(Uri uri,String exactName){
    if(!_sameOrigin(uri)||!_exact(RegExp(r'^[A-Za-z0-9._+-]{1,120}$'),exactName)
      ||exactName.startsWith('.')||!uri.toString().startsWith(config.assetRoot)){
      return false;
    }
    final tail=uri.toString().substring(config.assetRoot.length);
    final part=tail.split('/');
    if(part.length!=2||part[1]!=exactName||
      !_exact(RegExp(r'^v\d{1,4}\.\d{1,4}\.\d{1,4}-beta\.\d{1,4}\+\d{1,10}$'),part[0])){
      return false;
    }
    final version=part[0].substring(1,part[0].lastIndexOf('+'));
    return exactName==(config.platform==CoderPlatform.android
      ?'app-release.apk':'AIVEXUS-AI-Coder-$version-x64-Setup.exe');
  }

  Future<CoderHttpResponse> _request(Uri uri,{required String accept}) async {
    // All callers have already validated exact URI. Never fetch redirects,
    // re-send tokens to a CDN or read browser/session credentials.
    final token=await ownerToken().timeout(const Duration(seconds:10));
    if(token==null||!_exact(RegExp(r'^[A-Za-z0-9._~+/-]{16,4096}={0,2}$'),token)){
      throw const FormatException('Owner authorization unavailable');
    }
    final response=await _get(uri,{
      HttpHeaders.authorizationHeader:'Bearer $token',
      HttpHeaders.acceptHeader:accept,
      HttpHeaders.acceptEncodingHeader:'identity',
      HttpHeaders.cacheControlHeader:'no-store',
    });
    if(response.status!=200||
      (response.contentEncoding!=null&&response.contentEncoding!='identity')){
      response.close();
      throw const FormatException('Private update response rejected');
    }
    return response;
  }

  Future<void> _read(CoderHttpResponse response,int maximumBytes,
    FutureOr<void> Function(List<int>) consume) async{
    var total=0;
    final deadline=Stopwatch()..start();
    await for(final bytes in response.body.timeout(_idle)){
      if(deadline.elapsed>_whole||bytes.length>maximumBytes-total){
        throw const FormatException('Private update response exceeded limit');
      }
      total+=bytes.length;
      await consume(bytes);
    }
    if(total!=response.contentLength||total==0){
      throw const FormatException('Private update response length mismatch');
    }
  }

  @override Future<String> readManifest(Uri exactUri,{required int maximumBytes}) async{
    if(exactUri!=config.manifestUri||!_sameOrigin(exactUri)||
      maximumBytes<1||maximumBytes>_manifestLimit){
      throw const FormatException('Unapproved manifest request');
    }
    final response=await _request(exactUri,accept:'application/json');
    try{
      final type=response.contentType?.split(';').first.trim().toLowerCase();
      if(type!='application/json'||response.contentLength<1||
        response.contentLength>maximumBytes){
        throw const FormatException('Private manifest response rejected');
      }
      final bytes=<int>[];
      await _read(response,maximumBytes,bytes.addAll);
      return utf8.decode(bytes,allowMalformed:false);
    }finally{response.close();}
  }

  @override Future<File> download(Uri exactUri,{required String exactName,
    required int maximumBytes}) async{
    if(!_asset(exactUri,exactName)||maximumBytes<65536||maximumBytes>_maxAsset){
      throw const FormatException('Unapproved asset request');
    }
    // Native host is responsible for OS ACL, but reject alias/symlink roots
    // and never use a user-supplied filename or shared Downloads directory.
    final root=privateStagingRoot.absolute;
    if(await FileSystemEntity.type(root.path,followLinks:false)!=FileSystemEntityType.directory||
      await root.resolveSymbolicLinks()!=root.path){
      throw const FormatException('Private update staging unavailable');
    }
    final response=await _request(exactUri,accept:'application/octet-stream');
    Directory? stage;
    RandomAccessFile? writer;
    try{
      final type=response.contentType?.split(';').first.trim().toLowerCase();
      if(type!='application/octet-stream'||response.contentLength!=maximumBytes){
        throw const FormatException('Private asset response rejected');
      }
      stage=await root.createTemp('candidate-');
      final file=File('${stage.path}${Platform.pathSeparator}$exactName');
      await file.create(exclusive:true);
      final opened=await file.open(mode:FileMode.writeOnly);
      writer=opened;
      await _read(response,maximumBytes,(bytes) async{
        await opened.writeFrom(bytes);
      });
      await opened.flush();
      await opened.close();
      writer=null;
      // The session independently verifies full SHA256 and native signer
      // before launch; this transport verifies only framing and staging.
      return file;
    }catch(_){
      if(writer!=null)await writer.close();
      // Delete only the newly created isolated staging directory, never root.
      if(stage!=null)await stage.delete(recursive:true);
      rethrow;
    }finally{response.close();}
  }
}
