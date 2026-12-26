
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'coder_private_http_feed.dart';
import 'coder_private_update.dart';
import 'coder_release_policy.dart';

/// Public release distribution only. No account, cookies, PAT, owner-only
/// services, generic GitHub client, paid API, or automatic installation.
class CoderPublicGitHubFeed implements CoderPrivateFeed,CoderStagedCandidateLifecycle {
  CoderPublicGitHubFeed({required this.config,required this.privateStagingRoot,
    CoderHttpGet? get}):_get=get??coderHttpsGet {
    if(!config.usesPublicGithub)throw const FormatException('Public release configuration required');
  }
  final CoderPrivateFeedConfig config;
  final Directory privateStagingRoot;
  final CoderHttpGet _get;
  static const repositoryId=1508533537;
  static const ownerId=277179741;
  static const repository=CoderPrivateFeedConfig.repository;
  static const _api='https://api.github.com/repos/$repository';
  static const _cdn={'release-assets.githubusercontent.com','objects.githubusercontent.com'};
  static const _idle=Duration(seconds:20);
  static const _whole=Duration(minutes:15);
  _Offer? _offer;
  final _issued=Map<File,Directory>.identity();

  bool _exact(RegExp pattern,String text)=>pattern.firstMatch(text)?.end==text.length;
  bool _sha(Object? value,int n)=>value is String&&value.length==n&&
    _exact(RegExp(r'^[a-f0-9]+$'),value);
  bool _id(Object? value)=>value is int&&value>0&&value<=9007199254740991;
  Never _reject()=>throw const FormatException('Public release rejected');
  Map<String,dynamic> _object(Object? value)=>value is Map<String,dynamic>?value:_reject();

  Future<CoderHttpResponse> _request(Uri uri,String accept) async {
    // All URIs are constructed by this class, or independently validated
    // short-lived HTTPS CDN redirects. Never transmit any credential.
    final response=await _get(uri,{
      HttpHeaders.acceptHeader:accept,
      HttpHeaders.acceptEncodingHeader:'identity',
      HttpHeaders.cacheControlHeader:'no-store',
      HttpHeaders.userAgentHeader:'AIVEXUS-AI-Coder-Updater',
      if(uri.host=='api.github.com')'X-GitHub-Api-Version':'2026-03-10',
    }).timeout(const Duration(seconds:25));
    if(response.contentEncoding!=null&&response.contentEncoding!='identity'){
      response.close();_reject();
    }
    return response;
  }

  Future<void> _read(CoderHttpResponse response,int maximum,
    Future<void> Function(List<int>) consume,{int? exact}) async {
    if(response.contentLength>maximum||
      (exact!=null&&response.contentLength>=0&&response.contentLength!=exact))_reject();
    final clock=Stopwatch()..start();
    var total=0;
    await for(final chunk in response.body.timeout(_idle)){
      if(clock.elapsed>_whole||chunk.length>maximum-total)_reject();
      total+=chunk.length;
      await consume(chunk);
    }
    if(total==0||(response.contentLength>=0&&total!=response.contentLength)||
      (exact!=null&&total!=exact))_reject();
  }

  Future<Object?> _json(Uri uri,{int maximum=524288}) async{
    final r=await _request(uri,'application/vnd.github+json');
    try{
      final mime=r.contentType?.split(';').first.trim().toLowerCase();
      if(r.status!=200||!const {'application/json','application/vnd.github+json'}.contains(mime))_reject();
      final bytes=<int>[];
      await _read(r,maximum,(chunk)async{bytes.addAll(chunk);});
      return jsonDecode(utf8.decode(bytes,allowMalformed:false));
    }finally{r.close();}
  }

  Future<void> _repository() async{
    final r=_object(await _json(Uri.parse(_api)));
    if(!_id(r['id'])||r['id']!=repositoryId||r['full_name']!=repository||
      !_id(_object(r['owner'])['id'])||_object(r['owner'])['id']!=ownerId||r['private']!=false||
      r['visibility']!='public'||r['archived']!=false||r['disabled']!=false)_reject();
  }

  // First approved publication must create a lightweight exact source tag.
  // Never infer source from target_commitish='main' or a mutable branch.
  Future<String> _tagCommit(String tag) async{
    final data=_object(await _json(Uri.parse('$_api/git/ref/tags/${Uri.encodeComponent(tag)}')));
    final obj=_object(data['object']);
    if(data['ref']!='refs/tags/$tag'||obj['type']!='commit'||!_sha(obj['sha'],40))_reject();
    return obj['sha'] as String;
  }

  _Asset _asset(List<dynamic> assets,String name,String tag,int maximum){
    final matches=assets.where((a)=>a is Map&&a['name']==name).toList();
    if(matches.length!=1)_reject();
    final a=_object(matches.single);
    final id=a['id'],size=a['size'],digest=a['digest'];
    if(!_id(id)||size is! int||size<=0||size>maximum||
      digest is! String||!digest.startsWith('sha256:')||!_sha(digest.substring(7),64)||
      a['state']!='uploaded'||a['url']!='$_api/releases/assets/$id')_reject();
    final url=Uri.tryParse(a['browser_download_url'] is String?a['browser_download_url'] as String:'');
    if(url==null||url.scheme!='https'||url.host!='github.com'||url.hasPort||
      url.hasQuery||url.hasFragment||url.userInfo.isNotEmpty||
      url.pathSegments.join('/')!='$repository/releases/download/$tag/$name')_reject();
    return _Asset(id as int,name,size,digest.substring(7));
  }

  Future<CoderHttpResponse> _assetResponse(_Asset asset) async{
    var r=await _request(Uri.parse('$_api/releases/assets/${asset.id}'),'application/octet-stream');
    if(r.status==302){
      final target=Uri.tryParse(r.location??'');
      r.close();
      if(target==null||target.scheme!='https'||!_cdn.contains(target.host)||
        target.hasPort||target.userInfo.isNotEmpty||target.hasFragment||
        target.path.isEmpty)_reject();
      // One redirect only, fresh credential-free request. Signed CDN URLs
      // are ephemeral; no retained/logged query parameters.
      r=await _request(target,'application/octet-stream');
    }
    if(r.status!=200){
      r.close();_reject();
    }
    return r;
  }

  Future<String> _manifest(_Asset manifest) async{
    final r=await _assetResponse(manifest);
    try{
      final mime=r.contentType?.split(';').first.trim().toLowerCase();
      if(!const {'application/json','application/octet-stream'}.contains(mime))_reject();
      final bytes=<int>[];
      await _read(r,8192,(chunk)async{bytes.addAll(chunk);},exact:manifest.size);
      if(sha256.convert(bytes).toString()!=manifest.digest)_reject();
      return utf8.decode(bytes,allowMalformed:false);
    }finally{r.close();}
  }

  Future<_Offer> _discover() async{
    await _repository();
    final list=await _json(config.manifestUri);
    // Closed bounded release page; fail rather than silently miss candidates
    // when the repository eventually needs a reviewed pagination policy.
    if(list is! List||list.isEmpty||list.length>=20)_reject();
    final candidates=<({Map<String,dynamic> value,String tag,String version,int build})>[];
    final tagPattern=RegExp(r'^v(\d{1,4}\.\d{1,4}\.\d{1,4}-beta\.\d{1,4})\+([1-9]\d{0,9})$');
    for(final value in list){
      final rel=_object(value);
      if(rel['draft']!=false||rel['prerelease']!=true)continue;
      final tag=rel['tag_name'];
      if(tag is! String)continue;
      final m=tagPattern.firstMatch(tag);
      if(m==null||m.end!=tag.length)continue;
      final build=int.parse(m.group(2)!);
      if(build>2100000000||!_id(rel['id']))_reject();
      // No ambiguous two release identities for one build.
      if(candidates.any((c)=>c.build==build||c.tag==tag))_reject();
      candidates.add((value:rel,tag:tag,version:m.group(1)!,build:build));
    }
    if(candidates.isEmpty)_reject();
    candidates.sort((a,b)=>b.build.compareTo(a.build));
    final latest=candidates.first;
    final assets=latest.value['assets'];
    if(assets is! List||assets.length>20)_reject();
    final tag=latest.tag;
    final commit=await _tagCommit(tag);
    final installerName=config.platform==CoderPlatform.android?'app-release.apk':
      'AIVEXUS-AI-Coder-${latest.version}-x64-Setup.exe';
    final manifestName='ai-coder-${config.platform.name}-beta.json';
    final asset=_asset(assets,installerName,tag,config.publicMaximumBytes);
    final manifest=_asset(assets,manifestName,tag,8192);
    if(asset.id==manifest.id||asset.size<65536)_reject();
    final raw=await _manifest(manifest);
    final m=_object(jsonDecode(raw));
    final fields={'schema','repository','repository_id','owner_id','target','platform',
      'release_id','tag','asset_id','source_commit','signer_sha256','version',
      'versionCode','channel','min_supported','asset_url','asset_name','asset_size','asset_sha256'};
    if(m.keys.toSet().difference(fields).isNotEmpty||fields.difference(m.keys.toSet()).isNotEmpty||
      RegExp(r'"(?:[^"\\]|\\.)*"\s*:').allMatches(raw).length!=fields.length||
      m['schema'] is! int||m['schema']!=1||m['repository']!=repository||!_id(m['repository_id'])||m['repository_id']!=repositoryId||
      !_id(m['owner_id'])||m['owner_id']!=ownerId||m['target']!=config.target||m['platform']!=config.platform.name||
      !_id(m['release_id'])||m['release_id']!=latest.value['id']||m['tag']!=tag||!_id(m['asset_id'])||m['asset_id']!=asset.id||
      m['source_commit']!=commit||m['signer_sha256']!=config.signerSha256||
      m['version']!=latest.version||m['versionCode'] is! int||m['versionCode']!=latest.build||m['channel']!='beta'||
      m['asset_name']!=asset.name||m['asset_size'] is! int||m['asset_size']!=asset.size||m['asset_sha256']!=asset.digest||
      m['asset_url']!='${config.assetRoot}$tag/${asset.name}')_reject();
    // Translate verified transport identity into the existing manifest gate.
    // This does not claim that public metadata proves native package signing.
    for(final key in ['repository_id','owner_id','release_id','tag','asset_id']){m.remove(key);}
    return _Offer(jsonEncode(m),asset,manifest,latest.value['id'] as int,tag,commit);
  }

  @override Future<String> readManifest(Uri exactUri,{required int maximumBytes}) async{
    _offer=null;
    if(exactUri!=config.manifestUri||maximumBytes<1||maximumBytes>8192)_reject();
    final offer=await _discover();
    if(utf8.encode(offer.normalized).length>maximumBytes)_reject();
    _offer=offer;
    return offer.normalized;
  }

  @override Future<File> download(Uri exactUri,{required String exactName,
    required int maximumBytes}) async{
    final prior=_offer;
    _offer=null;
    if(prior==null||exactName!=prior.asset.name||maximumBytes!=prior.asset.size||
      maximumBytes>config.publicMaximumBytes||
      exactUri.toString()!='${config.assetRoot}${prior.tag}/${prior.asset.name}')_reject();
    // Re-fetch release/manifest/tag immediately before download, rejecting
    // any changed asset ID, digest, manifest, or newer selection.
    final fresh=await _discover();
    if(!fresh.matches(prior))_reject();
    final root=privateStagingRoot.absolute;
    if(await FileSystemEntity.type(root.path,followLinks:false)!=FileSystemEntityType.directory||
      await root.resolveSymbolicLinks()!=root.path)_reject();
    final r=await _assetResponse(fresh.asset);
    Directory? stage;
    RandomAccessFile? writer;
    File? owned;
    try{
      final mime=r.contentType?.split(';').first.trim().toLowerCase();
      if(!const {'application/octet-stream','application/vnd.android.package-archive',
        'application/x-msdownload'}.contains(mime))_reject();
      stage=await root.createTemp('public-candidate-');
      final file=File('${stage.path}${Platform.pathSeparator}$exactName');
      await file.create(exclusive:true);
      owned=file;
      final opened=await file.open(mode:FileMode.writeOnly);writer=opened;
      await _read(r,maximumBytes,(chunk)async{await opened.writeFrom(chunk);},exact:maximumBytes);
      await opened.flush();await opened.close();writer=null;
      if((await sha256.bind(file.openRead()).first).toString()!=fresh.asset.digest)_reject();
      _issued[file]=stage;
      return file;
    }catch(_){
      if(writer!=null)await writer.close();
      if(stage!=null){
        if(config.platform==CoderPlatform.android){
          await _discardAndroidStage(stage,owned);
        }else{await stage.delete(recursive:true);}
      }
      rethrow;
    }finally{r.close();}
  }

  /// Only the exact File object issued by this transport owns this cleanup.
  /// Never recurse or follow a replaced path; leave ambiguous data untouched.
  @override Future<void> finishCandidate(File candidate,{required bool keepForInstaller})async{
    final stage=_issued.remove(candidate);
    if(stage==null||keepForInstaller||config.platform!=CoderPlatform.android)return;
    await _discardAndroidStage(stage,candidate);
  }

  Future<void> _discardAndroidStage(Directory stage,File? candidate)async{
    try{
      final root=privateStagingRoot.absolute,parent=stage.absolute;
      if(parent.parent.path!=root.path||
          (candidate!=null&&candidate.parent.absolute.path!=parent.path)||
          !parent.uri.pathSegments.where((x)=>x.isNotEmpty).last.startsWith('public-candidate-')||
          (candidate!=null&&candidate.uri.pathSegments.last!='app-release.apk')||
          await FileSystemEntity.type(root.path,followLinks:false)!=FileSystemEntityType.directory||
          await FileSystemEntity.type(parent.path,followLinks:false)!=FileSystemEntityType.directory||
          await root.resolveSymbolicLinks()!=root.path||
          await parent.resolveSymbolicLinks()!=parent.path)return;
      if(candidate!=null){
        final type=await FileSystemEntity.type(candidate.path,followLinks:false);
        if(type==FileSystemEntityType.file){
          if(await candidate.resolveSymbolicLinks()!=candidate.absolute.path)return;
          await candidate.delete();
        }else if(type!=FileSystemEntityType.notFound){return;}
      }
      // Only remove the now empty candidate directory. Foreign files survive.
      if(await parent.list(followLinks:false).isEmpty)await parent.delete();
    }catch(_){/* Ambiguous/replaced/unavailable staging is deliberately retained. */}
  }
}
class _Asset{
  const _Asset(this.id,this.name,this.size,this.digest);
  final int id,size;
  final String name,digest;
  bool matches(_Asset other)=>id==other.id&&name==other.name&&size==other.size&&digest==other.digest;
}
class _Offer{
  const _Offer(this.normalized,this.asset,this.manifest,this.releaseId,this.tag,this.commit);
  final String normalized,tag,commit;
  final _Asset asset,manifest;
  final int releaseId;
  bool matches(_Offer other)=>normalized==other.normalized&&asset.matches(other.asset)&&
    manifest.matches(other.manifest)&&releaseId==other.releaseId&&tag==other.tag&&commit==other.commit;
}
