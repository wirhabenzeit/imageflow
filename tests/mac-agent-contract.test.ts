import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { test } from 'node:test';
import { promisify } from 'node:util';
import { fixtureFiles } from '../mac/Tests/AgentsTests/Generator/cases';

// The agent interface of the native app (mac/Sources/Agents), generated from src/mcp-contract.ts and src/mcp-results.ts,
// and the cases its Swift tests replay.

const run = promisify(execFile);
const resources = 'mac/Sources/Agents/Resources/';

test('the generated Swift contract is what the schemas say', async () => {
  // Rejects with the message of the script, which names the file and the command that writes it.
  await run(process.execPath, ['scripts/generate-mcp-contract.mjs', '--check']);
});

test('the cases of the Swift tests are what TypeScript answers today', async () => {
  for (const { path, text } of fixtureFiles()) {
    assert.ok(await readFile(path, 'utf8') === text, path + ' is out of date. Run `node mac/Tests/AgentsTests/Generator/generate.mjs` and commit the result.');
  }
});

test('the calls the Swift tests repeat are answered as the service answers them today', async () => {
  await run(process.execPath, ['mac/Tests/AgentToolsTests/Generator/generate.mjs', '--check']);
});

test('every message written for agents, and every kind of check, occurs in a case', async () => {
  const errors = fixtureFiles().map(({ text }) => text).join('\n'), occurs = (message: string) => errors.includes(JSON.stringify(message).slice(1, -1).slice(0, 250));
  const { schemas } = JSON.parse(await readFile(resources + 'mcp-rules.json', 'utf8')) as { schemas: { message?: string; checks?: { check: string; message?: string }[] }[] };
  const written = new Set(schemas.flatMap(({ message, checks = [] }) => [message, ...checks.map((check) => check.message)]).filter((message) => message !== undefined));
  assert.ok(written.size > 20);
  // The rules between arguments, whose messages stand in their code.
  const rules = [...(await readFile('src/mcp-contract.ts', 'utf8')).matchAll(/addIssue\(\{[^\n]*message: (?:option \+ )?'([^']+)'/g)].map(([, message]) => message);
  assert.equal(rules.length, 15);
  assert.deepEqual([...written, ...rules].filter((message) => !occurs(message)), []);
});

test('the catalog is byte for byte what the Electron app\'s MCP server lists', async (t) => {
  const bridge = join('.build', 'mac-agent-contract-bridge.cjs');
  await run(process.execPath, ['scripts/build-mcp.mjs', bridge]);
  // No app is there to describe its tools, so the bridge serves its own copy.
  const server = spawn(process.execPath, [bridge, '--connection', join('.build', 'no-such-connection.json')], { stdio: ['pipe', 'pipe', 'inherit'] });
  t.after(() => server.kill());
  const answers = createInterface({ input: server.stdout })[Symbol.asyncIterator]();
  const ask = async (id: number, method: string, params: object) => {
    server.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n');
    for (;;) {
      const { value, done } = await answers.next();
      assert.ok(!done, 'The bridge ended.');
      if ((JSON.parse(value) as { id?: number }).id === id) return value;
    }
  };
  const catalog = JSON.parse(await readFile(resources + 'mcp-catalog.json', 'utf8')) as { instructions: string; tools: unknown[] };
  const hello = await ask(1, 'initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'test', version: '1' } });
  assert.ok(hello.includes('"instructions":' + JSON.stringify(catalog.instructions)));
  server.stdin.write(JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }) + '\n');
  assert.ok((await ask(2, 'tools/list', {})).includes('{"tools":' + JSON.stringify(catalog.tools) + '}'));
});
