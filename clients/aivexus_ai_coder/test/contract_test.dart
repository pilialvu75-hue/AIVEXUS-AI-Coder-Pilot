import 'package:flutter_test/flutter_test.dart';
import '../lib/contract.dart';
void main(){
  test('Navigation maps AI Orchestrator to exact repository and never to pilot', () {
    final repo=repositoryForTarget(aiOrchestrator)!;
    expect(repo.fullName, 'pilialvu75-hue/Ai-orchestrator-riserva');
    expect(repo.location(RepositorySection.root).toString(), 'https://github.com/pilialvu75-hue/Ai-orchestrator-riserva');
    for (final section in [RepositorySection.issues,RepositorySection.pulls,RepositorySection.actions]) {
      final uri=repo.location(section);
      expect(uri.toString(), 'https://github.com/pilialvu75-hue/Ai-orchestrator-riserva/${section.name}');
      expect(uri.hasQuery,isFalse);
      expect(uri.hasFragment,isFalse);
    }
    expect(repositoryForTarget(pilot)!.fullName,'pilialvu75-hue/AIVEXUS-AI-Coder-Pilot');
    for(final target in ['ADS Kill','VoiceBridge','AIVEXUS Web','AI Orchestrator/../../evil','unknown']) {
      expect(repositoryForTarget(target),isNull);
    }
  });
  test('Mode and target survive restart',(){
    final book=DraftBook().append(Draft('task',pilot,Mode.potenza));
    final recovered=DraftBook.decode(book.encode());
    expect(recovered.drafts.single.mode,Mode.potenza);
    expect(recovered.drafts.single.target,pilot);
  });
  test('Reject empty or unknown repository',(){
    expect(()=>Draft('',pilot,Mode.risparmio),throwsFormatException);
    expect(()=>Draft('a','unknown',Mode.risparmio),throwsFormatException);
  });
  test('Do not silently remove old drafts',(){
    final book=DraftBook(List.generate(10,(i)=>Draft('$i',pilot,Mode.risparmio)));
    expect(()=>book.append(Draft('11',pilot,Mode.risparmio)),throwsFormatException);
    expect(book.drafts.length,10);
  });
  test('Replace saved draft at full capacity without disturbing other drafts or notes', () {
    final notes = [ExternalNote('ADS Kill', 'Nota locale non verificata')];
    final original = DraftBook(
      List.generate(10, (i) => Draft('draft $i', pilot, Mode.risparmio)), notes,
    );
    final replacement = Draft('edited', 'AI Orchestrator', Mode.potenza);
    final edited = original.replace(4, replacement);
    expect(edited.drafts.length, 10);
    expect(edited.drafts[3].prompt, 'draft 3');
    expect(edited.drafts[4], same(replacement));
    expect(edited.drafts[5].prompt, 'draft 5');
    expect(edited.notes.single, same(notes.single));
    expect(original.drafts[4].prompt, 'draft 4');
    final recovered = DraftBook.decode(edited.encode());
    expect(recovered.drafts[4].prompt, 'edited');
    expect(recovered.drafts[4].target, 'AI Orchestrator');
    expect(recovered.drafts[4].mode, Mode.potenza);
    expect(recovered.notes.single.text, notes.single.text);
  });
  test('Reject unsupported archive version',()=>expect(()=>DraftBook.decode('{"version":2}'),throwsFormatException));
  test('Reject forged supervisor and unscoped threads',(){
    final event={'actor':'supervisor','stage':'replyReceived','threadId':'t','repo':'r','eventId':'e','text':'Hi'};
    expect(()=>ThreadEvent.verified(event,authenticatedAuthor:Actor.owner,allowedThreads:{'t'},allowedRepos:{'r'}),throwsFormatException);
    expect(()=>ThreadEvent.verified(event,authenticatedAuthor:Actor.supervisor,allowedThreads:{'other'},allowedRepos:{'r'}),throwsFormatException);
    expect(ThreadEvent.verified(event,authenticatedAuthor:Actor.supervisor,allowedThreads:{'t'},allowedRepos:{'r'}).actor,Actor.supervisor);
  });
}
