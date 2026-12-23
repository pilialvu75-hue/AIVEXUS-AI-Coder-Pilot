import test from 'node:test';
import assert from 'node:assert/strict';
import { probe, prompt } from './probe.mjs';
test('unverified billing or missing key never constructs client', async () => {
  const never = () => { throw Error('unexpected'); };
  for (const env of [{}, { COPILOT_GITHUB_TOKEN: 'test' }, { COPILOT_INCLUDED_CREDITS_VERIFIED: 'true' }]) {
    assert.equal((await probe(env, never)).status, 'SKIPPED_UNVERIFIED');
  }
});
test('isolated no-tool synthetic probe and cleanup', async () => {
  let stopped = 0, destroyed = 0, invoked = 0;
  let outcome = await probe({COPILOT_GITHUB_TOKEN:'synthetic',COPILOT_INCLUDED_CREDITS_VERIFIED:'true'}, async ({token,cwd}) => {
    assert.equal(token, 'synthetic'); assert.ok(cwd.includes('aivexus-copilot-'));
    return {
      start: async () => {},
      createSession: async opts => {
        assert.deepEqual(opts.tools.availableTools, []);
        assert.equal((await opts.permissions.onRequest()).kind, 'denied-by-rules');
        assert.equal(opts.state.enableCrossSessionStore, false);
        return {sendAndWait: async (req, timeout) => { invoked++; assert.equal(req.prompt,prompt);assert.equal(timeout,90000);return {data:{content:'4'}}; },
          disconnect: async () => {destroyed++;}};
      },
      stop: async () => {stopped++;},
    };
  });
  assert.equal(outcome.status,'PASS'); assert.equal(invoked,1); assert.equal(destroyed,1); assert.equal(stopped,1);
});
test('unexpected output fails closed',async () => {
  const f=async () => ({start:async()=>{}, createSession:async()=>({sendAndWait:async()=>({data:{content:'other'}}),disconnect:async()=>{}}),stop:async()=>{}});
  assert.equal((await probe({COPILOT_GITHUB_TOKEN:'synthetic',COPILOT_INCLUDED_CREDITS_VERIFIED:'true'},f)).status,'FAIL_FORMAT');
});
