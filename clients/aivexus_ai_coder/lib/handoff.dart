import 'contract.dart';

const pilotRepository = 'pilialvu75-hue/AIVEXUS-AI-Coder-Pilot';
const handoffHeader = 'AIVEXUS-HANDOFF/1';
const maxExternalNote = 8000;
const allowedPilotPaths = {'demo/calculator.py'};

// Heuristic only: absence of a match is not proof of safe-to-share content.
bool possibleSecret(String value) => RegExp(
  r'(-----BEGIN [A-Z ]*PRIVATE KEY-----|\b(?:gh[pousr]_|github_pat_|sk-(?:proj-)?|sk_|AIza|AKIA|nvapi-)[A-Za-z0-9_-]{12,}|\bbearer\s+\S{8,}|\b(?:api[_ -]?key|access[_ -]?token|password|secret|authorization)\s*[:=]\s*["\x27]?\S{6,})',
  caseSensitive: false,
).hasMatch(value);

String exportDraft(Draft draft) {
  if (possibleSecret(draft.prompt)) {
    throw const FormatException('Possible credential: export blocked');
  }
  return 'Progetto: ${draft.target}\nModalità richiesta: ${draft.mode.name}\n'
      'Bozza manuale del proprietario, non eseguire azioni senza verifica.\n\n${draft.prompt}';
}

/// A bounded, single-file text proposal. This deliberately is not an executable
/// diff or generic patch protocol. No writes or network calls exist here.
class ManualProposal {
  final String repo, base, path, content;
  const ManualProposal._(this.repo, this.base, this.path, this.content);

  factory ManualProposal.parse(String text, {
    required String expectedRepo,
    required String expectedBase,
  }) {
    if (text.length > maxExternalNote || text.contains('\u0000') ||
        possibleSecret(text)) {
      throw const FormatException('Unsafe or oversized note');
    }
    if (expectedRepo != pilotRepository ||
        !RegExp(r'^[a-f0-9]{40}$').hasMatch(expectedBase)) {
      throw const FormatException('Explicit pilot repository and exact base SHA required');
    }
    final normalized = text.replaceAll('\r\n', '\n');
    if (normalized.contains('\r')) {
      throw const FormatException('Malformed line endings');
    }
    final lines = normalized.split('\n');
    if (lines.length < 6 ||
        lines[0] != handoffHeader ||
        lines[1] != 'repo: $expectedRepo' ||
        lines[2] != 'base: $expectedBase' ||
        !lines[3].startsWith('path: ') ||
        lines[4] != '--- content ---') {
      throw const FormatException('Envelope or provenance mismatch');
    }
    final path = lines[3].substring(6);
    if (!allowedPilotPaths.contains(path)) {
      throw const FormatException('Path not allowlisted');
    }
    final content = lines.skip(5).join('\n');
    if (content.trim().isEmpty || content.length > 4000) {
      throw const FormatException('Empty or oversized file proposal');
    }
    return ManualProposal._(expectedRepo, expectedBase, path, content);
  }
  String get envelope => '$handoffHeader\nrepo: $repo\nbase: $base\npath: $path\n--- content ---\n$content';
}
