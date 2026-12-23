import 'dart:convert';

enum Mode { risparmio, potenza }
enum Actor { owner, supervisor, executor }
enum Stage { draft, queued, sent, replyReceived, providerRun }
const pilot = 'AIVEXUS-AI-Coder-Pilot';
const targets = <String>[pilot, 'AI Orchestrator', 'ADS Kill', 'VoiceBridge', 'AIVEXUS Web'];

class Draft {
  final String prompt;
  final String target;
  final Mode mode;
  Draft(this.prompt, this.target, this.mode) {
    if (prompt.trim().isEmpty || prompt.length > 2000 || !targets.contains(target)) {
      throw const FormatException('Invalid local draft');
    }
  }
  Map<String, Object> toJson() => {'prompt':prompt,'target':target,'mode':mode.name};
  factory Draft.fromJson(Map<String,dynamic> x) => Draft(x['prompt'] as String,x['target'] as String,Mode.values.byName(x['mode'] as String));
}
class DraftBook {
  final List<Draft> drafts;
  DraftBook([Iterable<Draft> items = const []]) : drafts = List.unmodifiable(items) {
    if (drafts.length > 10) throw const FormatException('Limit reached');
  }
  DraftBook append(Draft d) => DraftBook([...drafts,d]);
  DraftBook remove(int i) => DraftBook([...drafts]..removeAt(i));
  String encode() => jsonEncode({'version':1,'drafts':drafts.map((d)=>d.toJson()).toList()});
  factory DraftBook.decode(String text) {
    final x = jsonDecode(text) as Map<String,dynamic>;
    if (x['version'] != 1) throw const FormatException('Unknown local archive');
    return DraftBook((x['drafts'] as List).map((d)=>Draft.fromJson(d as Map<String,dynamic>)));
  }
}
abstract class DraftStorage {
  Future<String?> read();
  Future<void> write(String value);
}

// Future transport only: the authenticated server, never client text,
// determines identity and scope. No backend implementation exists yet.
class ThreadEvent {
  final String threadId, eventId, text, repo;
  final Actor actor;
  final Stage stage;
  final String? runId, model;
  ThreadEvent({required this.threadId,required this.eventId,required this.text,required this.repo,required this.actor,required this.stage,this.runId,this.model});
  factory ThreadEvent.verified(Map<String,dynamic> x,{required Actor authenticatedAuthor,required Set<String> allowedThreads,required Set<String> allowedRepos}) {
    String requiredText(String key,int max) {
      final value=x[key];
      if(value is! String || value.isEmpty || value.length>max) throw FormatException('Invalid '+key);
      return value;
    }
    final actor=Actor.values.byName(requiredText('actor',30));
    final stage=Stage.values.byName(requiredText('stage',30));
    final thread=requiredText('threadId',128);
    final repo=requiredText('repo',128);
    if(actor!=authenticatedAuthor || !allowedThreads.contains(thread) || !allowedRepos.contains(repo) || stage==Stage.draft) throw const FormatException('Unverified event');
    final model=x['model']==null?null:requiredText('model',128);
    final run=x['runId']==null?null:requiredText('runId',128);
    if(stage==Stage.providerRun && (actor!=Actor.executor || model==null || run==null)) throw const FormatException('Unverified provider run');
    return ThreadEvent(threadId:thread,eventId:requiredText('eventId',128),text:requiredText('text',8000),repo:repo,actor:actor,stage:stage,runId:run,model:model);
  }
}
