import test from 'node:test';
import assert from 'node:assert/strict';
import { access } from 'node:fs/promises';
import { probe, prompt } from './probe.mjs';

const verified = {
  COPILOT_GITHUB_TOKEN: 'synthetic',
  COPILOT_INCLUDED_CREDITS_VERIFIED: 'true',
  COPILOT_HARD_STOP_VERIFIED: 'true',
};
const fixtureIO = {
  makeTemp: async () => '/virtual/aivexus-copilot-fixture',
  removeTemp: async () => {},
  cleanupTimeoutMs: 30,
};
const neverSettles = () => new Promise(() => {});
const goodClient = (options = {}) => ({
  start: async () => {},
  createSession: async () => ({
    sendAndWait: async () => ({data:{content:'4'}}),
    disconnect: options.disconnect ?? (async () => {}),
  }),
  stop: options.stop ?? (async () => []),
  forceStop: options.forceStop ?? (async () => {}),
});

test('missing any required verification or token never constructs client or temp', async () => {
  const never = () => { throw Error('unexpected'); };
  for (const key of Object.keys(verified)) {
    const outcome = await probe({...verified,[key]:''}, never, {makeTemp:never});
    assert.equal(outcome.status,'SKIPPED_UNVERIFIED');
  }
  assert.equal((await probe({}, never, {makeTemp:never})).status,'SKIPPED_UNVERIFIED');
});

test('isolated no-tool synthetic probe and successful cleanup', async () => {
  let stopped = 0, disconnected = 0, invoked = 0, removed = 0;
  let outcome = await probe(verified, async ({token,cwd}) => {
    assert.equal(token, 'synthetic'); assert.ok(cwd.includes('aivexus-copilot-'));
    return {
      start: async () => {},
      createSession: async opts => {
        assert.deepEqual(opts.tools.availableTools, []);
        assert.equal((await opts.permissions.onRequest()).kind, 'denied-by-rules');
        assert.equal(opts.state.enableCrossSessionStore, false);
        return {sendAndWait: async (req, timeout) => {
          invoked++; assert.equal(req.prompt,prompt);assert.equal(timeout,90000);
          return {data:{content:'4'}};
        }, disconnect: async () => {disconnected++;}};
      },
      stop: async () => {stopped++; return [];},
      forceStop: async () => {throw Error('unexpected force stop');},
    };
  }, {...fixtureIO, removeTemp:async()=>{removed++;}});
  assert.equal(outcome.status,'PASS');
  assert.equal(invoked,1); assert.equal(disconnected,1);
  assert.equal(stopped,1); assert.equal(removed,1);
});

test('unexpected output fails closed',async () => {
  const f=async () => ({
    start:async()=>{}, createSession:async()=>({
      sendAndWait:async()=>({data:{content:'other'}}),disconnect:async()=>{}}),
    stop:async()=>[],
  });
  assert.equal((await probe(verified,f,fixtureIO)).status,'FAIL_FORMAT');
});

test('hung disconnect has deadline; client stop and deletion still run', async () => {
  let stopped=0, removed=0;
  const outcome=await probe(verified,async()=>goodClient({
    disconnect:neverSettles, stop:async()=>{stopped++;return [];},
  }),{...fixtureIO, removeTemp:async()=>{removed++;}});
  assert.equal(outcome.status,'FAIL_CLEANUP');assert.equal(stopped,1);assert.equal(removed,1);
});

test('SDK stop resolves with error list, triggers forced stop and never reports PASS',async()=>{
  let forced=0, removed=0;
  const outcome=await probe(verified,async()=>goodClient({
    stop:async()=>[new Error('not logged')],forceStop:async()=>{forced++;},
  }),{...fixtureIO, removeTemp:async()=>{removed++;}});
  assert.equal(outcome.status,'FAIL_CLEANUP');assert.equal(forced,1);assert.equal(removed,1);
  assert.deepEqual(Object.keys(outcome),['status']);
});

test('SDK stop timeout and forceStop timeout both bounded', async () => {
  let forceStarted=0, removed=0;
  const result=await probe(verified,async()=>goodClient({
    stop:neverSettles,forceStop:()=>{forceStarted++;return neverSettles();},
  }),{...fixtureIO, removeTemp:async()=>{removed++;}});
  assert.equal(result.status,'FAIL_CLEANUP');assert.equal(forceStarted,1);assert.equal(removed,1);
});

test('temporary state cleanup failure cannot be reported PASS',async()=>{
  const result=await probe(verified,async()=>goodClient(),{
    ...fixtureIO,removeTemp:async()=>{throw Error('not logged');},
  });
  assert.equal(result.status,'FAIL_CLEANUP');
});

test('rejected stop also tries forced cleanup and fails closed',async()=>{
  let forced=0;
  const result=await probe(verified,async()=>goodClient({
    stop:async()=>{throw Error('not logged');},forceStop:async()=>{forced++;},
  }),fixtureIO);
  assert.equal(result.status,'FAIL_CLEANUP');assert.equal(forced,1);
});

test('real filesystem removes isolated temp directory on clean mocked run',async()=>{
  let actualCwd;
  const result=await probe(verified,async({cwd})=>{
    actualCwd=cwd;
    await access(cwd);
    return goodClient();
  });
  assert.equal(result.status,'PASS');
  assert.ok(actualCwd.includes('aivexus-copilot-'));
  await assert.rejects(access(actualCwd),{code:'ENOENT'});
});
