// The Settings window without a book: each of its panes, the settings of an Electron install that are taken over once, the plugin for Lightroom Classic, access to Photos, and adding ImageFlow to agent apps.
// All of it is in a temporary home, with programs that only note what they were asked, and a fake Photos library.
// Usage: npm run build && bash mac/build.sh && node mac/checks/settings.mjs [folder for a picture of each pane]
import assert from 'node:assert/strict';
import { chmod, mkdir, readFile, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { launch } from './document-app.mjs';

const out = process.argv[2];
const program = async (path, script) => { await mkdir(dirname(path), { recursive: true }); await writeFile(path, '#!/bin/sh\n' + script); await chmod(path, 0o755); };

let photos;
const app = await launch({ source: null, env: { get IMAGEFLOW_FAKE_PHOTOS() { return photos; } }, prepare: async ({ work, home, userData }) => {
  await writeFile(join(userData, 'settings.json'), JSON.stringify({ appearance: 'dark', agentAccess: true, keepOriginals: false }));
  photos = join(work, 'photos.json');
  await writeFile(photos, JSON.stringify({ status: 'notDetermined', onRequest: 'authorized', assets: [] }));
  await mkdir(join(home, 'Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app'), { recursive: true });
  // Claude Code has ImageFlow of another place; Codex, which the ChatGPT app has with it, does not have it.
  await writeFile(join(home, '.claude.json'), JSON.stringify({ mcpServers: { imageflow: { command: '/elsewhere/imageflow-mcp', args: [] } } }));
  await program(join(home, '.local/bin/claude'), `[ "$1" = --version ] && echo 2.1.0 && exit\necho "$@" >> '${home}/claude.log'\n[ "$2" = remove ] && exit\nshift 6\nprintf '{"mcpServers":{"imageflow":{"command":"%s","args":["%s","%s"]}}}' "$@" > '${home}/.claude.json'\n`);
  await program(join(home, 'Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex'), `[ "$1" = --version ] && echo 1.0.0 && exit\necho 'the settings are locked' >&2\nexit 1\n`);
  await program(join(home, '.local/bin/agy'), 'echo 1.6.0\n');
} });
try {
  const settings = (more = {}) => app.ask({ cmd: 'settings', ...more });
  const says = async (pane, text) => {
    let now;
    const said = async () => { now = await settings(); assert.equal(now.pane, pane); return now.texts.some((one) => one.includes(text)); };
    await app.until(pane + ' says ' + text, said, 40).catch((error) => { throw new Error(error.message + '\nIt says: ' + now?.texts.join(' | ')); });
    return now;
  };
  const picture = async (name) => { if (out) { await new Promise((done) => setTimeout(done, 400)); await settings({ path: join(out, 'settings-' + name + '.png') }); } };
  await app.until('the app answers', () => settings().catch(() => undefined));

  await app.ask({ cmd: 'menu', path: ['ImageFlow', 'Settings…'] });
  let now = await settings();
  assert.deepEqual([now.pane, now.title, now.isVisible, now.isDark], ['general', 'General', true, true]);
  assert.deepEqual(now.tabs, ['General', 'Sources', 'Sync', 'Agents']);
  await picture('general-dark');
  now = await settings({ press: 'Light' });
  assert.equal((await settings()).isDark, false);
  assert.match(now.texts.join(' '), /Version \d+\.\d+/);
  // A development build cannot be updated, says so, and looks for nothing (mac/checks/upgrade.mjs has one that can be).
  assert.ok(now.texts.includes('Updates are available in the signed macOS release of ImageFlow.'), now.texts.join('|'));
  assert.deepEqual(now.buttons, []);
  await picture('general');
  const mine = async () => JSON.parse(await readFile(join(app.userData, 'native-settings.json'), 'utf8'));
  assert.deepEqual(await mine(), { agentAccess: true, appearance: 'light', keepOriginals: false });
  console.log('ok   General, and the settings of the Electron app');

  const heights = new Set([now.size[1]]);
  await settings({ pane: 'sources' });
  await says('sources', 'Plugin not installed');
  await picture('sources-before');
  await settings({ press: 'Install Plugin' });
  now = await says('sources', 'Not running');
  assert.ok(now.texts.some((one) => /^Installed the ImageFlow plugin \d/.test(one)), now.texts.join('|'));
  assert.match(await readFile(join(app.home, 'Library/Application Support/Adobe/Lightroom/Modules/ImageFlow.lrplugin/Info.lua'), 'utf8'), /VERSION/);
  assert.ok(now.buttons.includes('Reinstall'));
  await settings({ press: 'Open Lightroom Classic' });
  await settings({ press: 'Allow Access…' });
  now = await says('sources', 'Allowed to read the Photos library');
  assert.ok(now.outside.includes('-a Adobe Lightroom Classic'));
  await picture('sources');
  heights.add((await settings()).size[1]);
  console.log('ok   Sources: the plugin, Lightroom Classic and access to Photos');

  await app.ask({ cmd: 'syncSettings' });
  now = await says('sync', 'Off');
  assert.equal(now.title, 'Sync');
  await picture('sync');
  heights.add(now.size[1]);
  await app.ask({ cmd: 'syncSettings', choose: 'Folder', folder: app.work });
  await says('sync', 'On');
  // Beside the books the templates of this Mac sync, of which it has none: nothing is written for that.
  await says('sync', 'Templates: Up to date');
  assert.equal(await readFile(join(app.work, 'remote.json')).then(() => true, () => false), false);
  await picture('sync-folder');
  assert.equal((await mine()).sync.kind, 'folder');
  await app.ask({ cmd: 'syncSettings', choose: 'Off' });
  await app.until('nothing is said of the templates', async () => !(await settings()).texts.some((one) => one.startsWith('Templates')), 10);
  console.log('ok   Sync');

  await app.ask({ cmd: 'menu', path: ['ImageFlow', 'Connect an Agent…'] });
  now = await says('agents', 'Antigravity');
  assert.deepEqual(now.buttons, ['Add: Claude Desktop', 'Add: ChatGPT & Codex', 'Update: Claude Code', 'Add: Antigravity', 'Copy MCP Configuration']);
  assert.ok(now.texts.includes('On. No agent is connected.'), now.texts.join('|'));
  await picture('agents-before');
  await settings({ press: 'Update: Claude Code' });
  now = await says('agents', 'Start a new session to load ImageFlow.');
  await app.until('Claude Code has it', async () => (await settings()).buttons.includes('Add Again: Claude Code'));
  assert.match(await readFile(join(app.home, 'claude.log'), 'utf8'), /^mcp remove --scope user imageflow\nmcp add --scope user imageflow -- \/.*\/Contents\/Helpers\/imageflow-mcp --connection \/.*mcp-connection\.json\n$/);
  await settings({ press: 'Add: ChatGPT & Codex' });
  await says('agents', 'the settings are locked');
  await settings({ press: 'Add: Claude Desktop' });
  now = await says('agents', 'Claude Desktop was not found');
  assert.ok(now.outside.some((one) => one.endsWith('/ImageFlow.mcpb')));
  await settings({ press: 'Copy MCP Configuration' });
  now = await settings();
  assert.ok(now.buttons.includes('Copied'));
  assert.equal(JSON.parse(now.outside.at(-1)).mcpServers.imageflow.args[1], join(app.userData, 'mcp-connection.json'));
  await picture('agents');
  heights.add(now.size[1]);
  assert.ok(heights.size > 2, 'the window is as tall as its pane: ' + [...heights]);
  console.log('ok   Agents: adding ImageFlow, what went wrong, and the configuration');

  await app.ask({ cmd: 'menu', path: ['File', 'Close'] });
  await app.until('the window has closed', async () => !(await settings()).isVisible, 10);
  console.log('ok   File › Close closes it');
} catch (error) {
  console.log('FAIL ' + (error.stack ?? error) + '\n' + app.log.slice(-1500));
  process.exitCode = 1;
} finally { await app.stop(); }
