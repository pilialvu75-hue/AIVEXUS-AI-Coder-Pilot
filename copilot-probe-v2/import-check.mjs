import { CopilotClient, RuntimeConnection } from '@microsoft/copilot-sdk';
import assert from 'node:assert/strict';
assert.equal(typeof CopilotClient, 'function');
assert.equal(typeof RuntimeConnection.forSpawnedStdio, 'function');
console.log('SDK_IMPORT_PASS');
