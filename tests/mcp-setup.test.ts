import assert from 'node:assert/strict';
import { execFileSync, spawnSync } from 'node:child_process';
import { appendFile, chmod, mkdir, mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { addToAntigravity, addToClaudeCode, addToCodex, addToOpenCode, addToPi, bridgeLaunch, claudeExtension, findCodex, findCommand, foundCommands, installedAgents } from '../desktop/mcp-setup';
import { mcpTools } from '../src/mcp-contract';

const launch = bridgeLaunch('/Applications/Image Flow.app/Contents/MacOS/ImageFlow', '/Applications/Image Flow.app/Contents/Resources/app.asar.unpacked/mcp-bridge.cjs', "/Users/me/Library/Application Support/ImageFlow/mcp-connection.json");

test('the bridge launches through the app executable in Node mode', () => {
  assert.deepEqual(launch.env, { ELECTRON_RUN_AS_NODE: '1' });
  assert.deepEqual(launch.args.slice(1), ['--connection', '/Users/me/Library/Application Support/ImageFlow/mcp-connection.json']);
});

test('Claude Code registration replaces an earlier entry and names the server before its variables', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-claude-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const claude = join(folder, 'claude');
  const log = join(folder, 'args.log');
  await writeFile(claude, `#!/usr/bin/env node\nrequire('fs').appendFileSync(${JSON.stringify(log)}, JSON.stringify(process.argv.slice(2)) + '\\n');\n`);
  await chmod(claude, 0o755);
  await addToClaudeCode(claude, launch);
  assert.deepEqual((await readFile(log, 'utf8')).trim().split('\n').map((line) => JSON.parse(line)), [
    ['mcp', 'remove', '--scope', 'user', 'imageflow'],
    ['mcp', 'add', '--scope', 'user', 'imageflow', '-e', 'ELECTRON_RUN_AS_NODE=1', '--', launch.command, ...launch.args],
  ]);
});

test('installed agents are read from each app’s own files', async (t) => {
  const home = await mkdtemp(join(tmpdir(), 'imageflow-installed-'));
  t.after(() => rm(home, { recursive: true, force: true }));
  const folders = { home, appData: join(home, 'appData') };
  const write = async (file: string, content: unknown) => {
    await mkdir(join(home, file, '..'), { recursive: true });
    await writeFile(join(home, file), typeof content === 'string' ? content : JSON.stringify(content));
  };
  assert.deepEqual(await installedAgents(launch, folders), {});

  const extension = 'local.mcpb.imageflow.imageflow';
  const manifest = `appData/Claude/Claude Extensions/${extension}/manifest.json`;
  await write(manifest, { server: { mcp_config: { args: ['server/imageflow-mcp.sh', launch.command, ...launch.args] } } });
  const toml = (command: string) => `[mcp_servers.imageflow]\ncommand = ${JSON.stringify(command)}\nargs = ${JSON.stringify(launch.args)}\n\n[mcp_servers.imageflow.env]\nELECTRON_RUN_AS_NODE = "1"\n`;
  await write('.codex/config.toml', toml(launch.command));
  const plugin = (...scopes: string[]) => write('.claude/plugins/installed_plugins.json', { version: 2, plugins: { 'imageflow@imageflow': scopes.map((scope) => ({ scope })) } });
  await plugin('user');
  assert.deepEqual(await installedAgents(launch, folders), { claude: 'added', codex: 'added', 'claude-code': 'plugin' });

  await write(`appData/Claude/Claude Extensions Settings/${extension}.json`, { isEnabled: false });
  await write('.codex/config.toml', toml('/elsewhere/ImageFlow'));
  await appendFile(join(home, '.codex/config.toml'), `\n[mcp_servers.other]\ncommand = ${JSON.stringify(launch.command)}\n`);
  await write('.claude.json', { mcpServers: { imageflow: launch } });
  assert.deepEqual(await installedAgents(launch, folders), { claude: 'off', codex: 'outdated', 'claude-code': 'added' });

  // A copy in ~/Applications has the /Applications paths inside its own, and a comment is not an entry.
  const nested = bridgeLaunch('/Users/me' + launch.command, '/Users/me' + launch.args[0], launch.args[2]);
  await write('.codex/config.toml', `[mcp_servers.imageflow]\n# ${[launch.command, ...launch.args].map((part) => JSON.stringify(part)).join(' ')}\ncommand = '${nested.command}'\nargs = ${JSON.stringify(nested.args)}\n`);
  assert.equal((await installedAgents(launch, folders)).codex, 'outdated');
  assert.equal((await installedAgents(nested, folders)).codex, 'added');

  await write('.claude.json', { mcpServers: { imageflow: { command: launch.command, args: 1 } } });
  assert.equal((await installedAgents(launch, folders))['claude-code'], 'outdated');
  await write('.claude.json', {});
  for (const scopes of [[], ['project', 'local']]) {
    await plugin(...scopes);
    assert.equal((await installedAgents(launch, folders))['claude-code'], undefined);
  }
});

test('the Claude Desktop extension is a valid archive whose launcher starts the app bridge', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-mcpb-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const file = join(folder, 'ImageFlow.mcpb');
  const icon = await readFile(join(process.cwd(), 'resources', 'extension-icon.png'));
  await writeFile(file, claudeExtension({ launch, version: '1.2.3', tools: mcpTools, icon }));
  execFileSync('unzip', ['-tq', file]);
  const manifest = JSON.parse(execFileSync('unzip', ['-p', file, 'manifest.json'], { encoding: 'utf8' }));
  assert.equal(manifest.manifest_version, '0.2');
  assert.equal(manifest.icon, 'icon.png');
  assert.deepEqual(execFileSync('unzip', ['-p', file, 'icon.png']), icon);
  assert.equal(manifest.version, '1.2.3');
  assert.equal(manifest.server.type, 'binary');
  assert.equal(manifest.server.entry_point, 'server/imageflow-mcp.sh');
  assert.deepEqual(manifest.server.mcp_config.args, ['${__dirname}/server/imageflow-mcp.sh', launch.command, ...launch.args]);
  assert.deepEqual(manifest.tools.map((tool: { name: string }) => tool.name), mcpTools.map((tool) => tool.name));
  assert.match(execFileSync('unzip', ['-Z', file, 'server/imageflow-mcp.sh'], { encoding: 'utf8' }), /^-rwxr-xr-x/);

  execFileSync('unzip', ['-q', file, '-d', join(folder, 'extension')]);
  const script = join(folder, 'extension/server/imageflow-mcp.sh');
  const env = { PATH: process.env.PATH };
  const started = spawnSync('/bin/sh', [script, '/usr/bin/printenv', 'ELECTRON_RUN_AS_NODE'], { encoding: 'utf8', env });
  assert.equal(started.stdout.trim(), '1');
  const moved = spawnSync('/bin/sh', [script, '/missing/ImageFlow', 'bridge.cjs'], { encoding: 'utf8', env });
  assert.equal(moved.status, 1);
  assert.match(moved.stderr, /no longer at \/missing\/ImageFlow/);
});

test('ChatGPT and Codex registration runs codex mcp add with the launch configuration', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-codex-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const codex = join(folder, 'codex');
  const log = join(folder, 'args.json');
  await writeFile(codex, `#!/usr/bin/env node\nif (process.argv[2] !== '--version') require('fs').writeFileSync(${JSON.stringify(log)}, JSON.stringify(process.argv.slice(2)));\n`);
  await chmod(codex, 0o755);
  assert.equal(await findCodex([join(folder, 'missing'), codex]), codex);
  await addToCodex(codex, launch);
  assert.deepEqual(JSON.parse(await readFile(log, 'utf8')),
    ['mcp', 'add', 'imageflow', '--env', 'ELECTRON_RUN_AS_NODE=1', '--', launch.command, ...launch.args]);
});

test('OpenCode, Pi and Antigravity register through mcp add, in versions that have it', async (t) => {
  const folder = await mkdtemp(join(tmpdir(), 'imageflow-cli-'));
  t.after(() => rm(folder, { recursive: true, force: true }));
  const log = join(folder, 'args.json');
  const cli = async (name: string, version: string) => {
    const file = join(folder, name);
    await writeFile(file, `#!/usr/bin/env node\nif (process.argv[2] === '--version') console.log(${JSON.stringify(version)});\nelse require('fs').writeFileSync(${JSON.stringify(log)}, JSON.stringify(process.argv.slice(2)));\n`);
    await chmod(file, 0o755);
    return file;
  };
  const added = async () => JSON.parse(await readFile(log, 'utf8'));
  const server = ['imageflow', '--env', 'ELECTRON_RUN_AS_NODE=1', '--', launch.command, ...launch.args];

  const opencode = await cli('opencode', 'opencode v2.5.1');
  assert.equal(await findCommand('opencode', [await cli('opencode1', '1.14.0'), await cli('opencode-alpha', '2.0.0-alpha.1'), opencode]), opencode);
  await addToOpenCode(opencode, launch, folder);
  assert.deepEqual(await added(), ['mcp', 'add', '--global', ...server]);

  const pi = await cli('pi', '1.10.0');
  assert.equal(await findCommand('pi', [await cli('pi0', '0.98.0'), pi]), pi);
  assert.equal(await findCommand('pi', [await cli('other-pi', 'pi, the calculator')]), undefined);
  await addToPi(pi, launch);
  assert.deepEqual(await added(), ['mcp', 'add', ...server]);

  const agy = await cli('agy', '1.5.30');
  assert.equal(await findCommand('antigravity', [await cli('agy-old', '1.5.9'), agy]), agy);
  await addToAntigravity(agy, launch);
  assert.deepEqual(await added(), ['mcp', 'add', '--env', 'ELECTRON_RUN_AS_NODE=1', 'imageflow', '--', launch.command, ...launch.args]);

  // An entry in `opencode.jsonc` overrides what `mcp add` wrote to `opencode.json`.
  await mkdir(join(folder, '.config/opencode'), { recursive: true });
  const jsonc = (entry: object) => writeFile(join(folder, '.config/opencode/opencode.jsonc'), JSON.stringify({ mcp: { servers: { imageflow: entry } } }));
  await jsonc({ command: [launch.command, ...launch.args], disabled: true });
  await assert.rejects(addToOpenCode(opencode, launch, folder), /opencode\.jsonc/);
  await jsonc({ command: [launch.command, ...launch.args] });
  await addToOpenCode(opencode, launch, folder);
});

test('OpenCode, Pi and Antigravity entries are read from their config files', async (t) => {
  const home = await mkdtemp(join(tmpdir(), 'imageflow-cli-installed-'));
  t.after(() => rm(home, { recursive: true, force: true }));
  const installed = () => installedAgents(launch, { home, appData: join(home, 'appData') });
  await mkdir(join(home, '.config/opencode'), { recursive: true });
  await mkdir(join(home, '.pi/agent'), { recursive: true });
  const command = [launch.command, ...launch.args];
  const opencode = (file: string, entry: object) => writeFile(join(home, '.config/opencode', file), JSON.stringify({ mcp: { servers: { imageflow: entry } } }));
  const pi = (entry: object) => writeFile(join(home, '.pi/agent/mcp.json'), JSON.stringify({ mcpServers: { imageflow: entry } }));

  await mkdir(join(home, '.gemini/config'), { recursive: true });
  const agy = (entry: object) => writeFile(join(home, '.gemini/config/mcp_config.json'), JSON.stringify({ mcpServers: { imageflow: entry } }));
  await opencode('opencode.json', { type: 'local', command });
  await pi(launch);
  await agy({ ...launch, disabled: false });
  assert.deepEqual(await installed(), { opencode: 'added', pi: 'added', antigravity: 'added' });

  // Comments and trailing commas, beside a string that looks like both. The `.jsonc` file wins over the `.json` one.
  await writeFile(join(home, '.config/opencode/opencode.jsonc'), `{
  // servers
  "instructions": ["https://example.com/*,}"],
  "mcp": { "servers": { "imageflow": { "type": "local", "command": ${JSON.stringify(command)}, "disabled": true, /* off */ }, }, },
}`);
  await pi({ ...launch, enabled: false });
  await agy({ ...launch, disabled: true });
  assert.deepEqual(await installed(), { opencode: 'off', pi: 'off', antigravity: 'off' });

  await opencode('opencode.jsonc', { type: 'local', command: ['/elsewhere/ImageFlow'] });
  await pi({ command: '/elsewhere/ImageFlow', args: launch.args });
  await agy({ command: '/elsewhere/ImageFlow', args: launch.args });
  assert.deepEqual(await installed(), { opencode: 'outdated', pi: 'outdated', antigravity: 'outdated' });
});

test('command-line agents are found with one login shell, and each binary is asked once', async (t) => {
  const home = await mkdtemp(join(tmpdir(), 'imageflow-commands-'));
  const { HOME, SHELL } = process.env;
  t.after(async () => {
    Object.assign(process.env, { HOME, SHELL });
    await rm(home, { recursive: true, force: true });
  });
  const log = join(home, 'calls.log');
  const script = async (file: string, body: string) => {
    await mkdir(join(home, file, '..'), { recursive: true });
    await writeFile(join(home, file), `#!/usr/bin/env node\nrequire('fs').appendFileSync(${JSON.stringify(log)}, ${JSON.stringify(file + '\n')});\n${body}\n`);
    await chmod(join(home, file), 0o755);
    return join(home, file);
  };
  // This one reads its input to the end before it answers, so it needs that end.
  const pi = await script('.pi/agent/bin/pi', `process.stdin.resume(); process.stdin.on('end', () => console.log('0.9.0'));`);
  await mkdir(join(home, '.local/bin'), { recursive: true });
  await symlink(pi, join(home, '.local/bin/pi'));
  const opencode = await script('.opencode/bin/opencode', `console.log('opencode v2.5.1');`);
  const shell = await script('shell', `console.log('welcome'); console.log(${JSON.stringify(join(home, '.local/bin/pi'))});`);
  Object.assign(process.env, { HOME: home, SHELL: shell });

  const started = Date.now();
  assert.deepEqual(await foundCommands(), ['opencode']);
  assert.ok(Date.now() - started < 4000, 'no probe waited out its timeout');
  assert.deepEqual((await readFile(log, 'utf8')).trim().split('\n').sort(), ['.opencode/bin/opencode', '.pi/agent/bin/pi', 'shell']);
  assert.equal(await findCommand('opencode'), opencode);
});
