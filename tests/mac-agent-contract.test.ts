import { execFile } from 'node:child_process';
import { test } from 'node:test';
import { promisify } from 'node:util';

const run = promisify(execFile);

// The agent interface of the native app (mac/Sources/Agents), generated from src/mcp-contract.ts and src/mcp-results.ts.
test('the generated Swift contract is what the schemas say', async () => {
  // Rejects with the message of the script, which names the file and the command that writes it.
  await run(process.execPath, ['scripts/generate-mcp-contract.mjs', '--check']);
});
