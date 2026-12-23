import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

// A synthetic, owner-approved entitlement check only. No repo content or tools.
// The caller must enforce the zero additional-usage budget before setting flag.
export const prompt = 'What is two plus two? Return only the digit 4, no explanation.';
export async function probe(env, createClient) {
  const token = env.COPILOT_GITHUB_TOKEN;
  if (env.COPILOT_INCLUDED_CREDITS_VERIFIED !== 'true' || !token) {
    return { status: 'SKIPPED_UNVERIFIED' };
  }
  const cwd = await mkdtemp(join(tmpdir(), 'aivexus-copilot-'));
  let client;
  try {
    client = await createClient({ token, cwd });
    await client.start();
    const session = await client.createSession({
      model: 'auto',
      workingDirectory: cwd,
      tools: { availableTools: [], definitions: [] },
      permissions: { mode: 'manual', onRequest: async () => ({ kind: 'denied-by-rules', rules: [] }) },
      state: { enableCrossSessionStore: false, memory: { enabled: false } },
      github: { telemetryEnabled: false },
    });
    try {
      const result = await session.sendAndWait({ prompt }, 90000);
      return { status: result?.data?.content?.trim() === '4' ? 'PASS' : 'FAIL_FORMAT' };
    } finally { await session.disconnect(); }
  } catch {
    // Never log provider errors, auth headers, secrets, or model output.
    return { status: 'FAIL_RUNTIME' };
  } finally {
    try { if (client) await client.stop(); } finally { await rm(cwd, { force: true, recursive: true }); }
  }
}

async function makeClient({token,cwd}) {
  const { CopilotClient, RuntimeConnection } = await import('@microsoft/copilot-sdk');
  return new CopilotClient({
    mode: 'empty',
    runtime: RuntimeConnection.forSpawnedStdio({
      workingDirectory: cwd, baseDirectory: cwd,
      env: { PATH: process.env.PATH, HOME: cwd, TMPDIR: cwd, COPILOT_TELEMETRY_DISABLED: 'true' },
    }),
    github: { token, useLoggedInUser: false },
    observability: { logLevel: 'none' },
  });
}
if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  try {
    const result = await probe(process.env, makeClient);
    console.log('COPILOT_PROBE', result.status);
    process.exitCode = result.status === 'PASS' ? 0 : 1;
  } catch {
    console.log('COPILOT_PROBE FAIL_RUNTIME');
    process.exitCode = 1;
  }
}
