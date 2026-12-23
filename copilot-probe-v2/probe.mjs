import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';
import { writeSync } from 'node:fs';

// A synthetic, owner-approved entitlement check only. No repo content or tools.
// Confirm included credits and an independently verified hard spend cap first.
export const prompt = 'What is two plus two? Return only the digit 4, no explanation.';
// SDK 2.0.16 declares stop(): Promise<Error[]> and forceStop(): Promise<void>.
// Bound both cleanup calls: stop() can resolve with errors rather than reject.
async function within(operation, ms) {
  let timer;
  try {
    return await Promise.race([
      Promise.resolve().then(operation),
      new Promise((_, reject) => {
        timer = setTimeout(() => reject(new Error('deadline exceeded')), ms);
      }),
    ]);
  } finally { clearTimeout(timer); }
}

export async function probe(env, createClient, {
  makeTemp = () => mkdtemp(join(tmpdir(), 'aivexus-copilot-')),
  removeTemp = cwd => rm(cwd, { force: true, recursive: true }),
  cleanupTimeoutMs = 10000,
} = {}) {
  const token = env.COPILOT_GITHUB_TOKEN;
  if (env.COPILOT_INCLUDED_CREDITS_VERIFIED !== 'true' ||
      env.COPILOT_HARD_STOP_VERIFIED !== 'true' || !token) {
    return { status: 'SKIPPED_UNVERIFIED' };
  }
  if (!Number.isInteger(cleanupTimeoutMs) || cleanupTimeoutMs < 1 ||
      cleanupTimeoutMs > 10000) throw new Error('invalid cleanup deadline');
  const cwd = await makeTemp();
  let client, session;
  let status = 'FAIL_RUNTIME';
  let cleanupFailed = false;
  try {
    client = await createClient({ token, cwd });
    await client.start();
    session = await client.createSession({
      model: 'auto',
      workingDirectory: cwd,
      tools: { availableTools: [], definitions: [] },
      permissions: { mode: 'manual', onRequest: async () => ({ kind: 'denied-by-rules', rules: [] }) },
      state: { enableCrossSessionStore: false, memory: { enabled: false } },
      github: { telemetryEnabled: false },
    });
    const result = await session.sendAndWait({ prompt }, 90000);
    status = result?.data?.content?.trim() === '4' ? 'PASS' : 'FAIL_FORMAT';
  } catch {
    // Never log provider errors, auth headers, secrets, or model output.
    status = 'FAIL_RUNTIME';
  } finally {
    if (session) {
      try { await within(() => session.disconnect(), cleanupTimeoutMs); }
      catch { cleanupFailed = true; }
    }
    if (client) {
      // Even if disconnect() failed, separately try to stop the client.
      let stopped = false;
      try {
        const errors = await within(() => client.stop(), cleanupTimeoutMs);
        stopped = Array.isArray(errors) && errors.length === 0;
      } catch { /* fall through to forceStop */ }
      if (!stopped) {
        cleanupFailed = true;
        try { await within(() => client.forceStop(), cleanupTimeoutMs); }
        catch { /* FAIL_CLEANUP even if forced termination also fails. */ }
      }
    }
    try { await within(() => removeTemp(cwd), cleanupTimeoutMs); }
    catch { cleanupFailed = true; }
  }
  return { status: cleanupFailed ? 'FAIL_CLEANUP' : status };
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
    // Synchronous sanitized output before a forced process exit on cleanup
    // failure: a failed SDK shutdown must not keep the job falsely alive.
    writeSync(1, 'COPILOT_PROBE ' + result.status + '\n');
    if (result.status === 'FAIL_CLEANUP') process.exit(1);
    process.exitCode = result.status === 'PASS' ? 0 : 1;
  } catch {
    console.log('COPILOT_PROBE FAIL_RUNTIME');
    process.exitCode = 1;
  }
}
