import { execFile } from 'node:child_process';
import { access, constants, readFile, realpath } from 'node:fs/promises';
import { homedir } from 'node:os';
import { basename, delimiter, dirname, join } from 'node:path';
import { crc32 } from 'node:zlib';
import type { McpCommandAgent, McpInstalled, McpLaunch } from '../src/desktop';

/** The bridge runs inside ImageFlow's own executable in Node mode, so agents need no separate Node installation and
 * the bridge always matches the installed app. The connection path is fixed per user; enabling the connection again
 * rotates its credentials without changing this launch configuration. */
export function bridgeLaunch(executable: string, bridge: string, descriptorPath: string): McpLaunch {
  return { command: executable, args: [bridge, '--connection', descriptorPath], env: { ELECTRON_RUN_AS_NODE: '1' } };
}

// ---- Claude Desktop extension (.mcpb) ----

/** Starts ImageFlow's bridge. Arguments: the ImageFlow executable, then the bridge arguments. A shell entry point
 * keeps the extension valid when Claude Desktop does not preserve file modes and explains a moved app. */
const launcherScript = `#!/bin/sh
if [ ! -x "$1" ]; then
  echo "ImageFlow is no longer at $1. Open ImageFlow, choose ImageFlow → Connect an Agent… and add it to Claude Desktop again." >&2
  exit 1
fi
ELECTRON_RUN_AS_NODE=1 exec "$@"
`;

export function claudeExtension(options: { launch: McpLaunch; version: string; tools: { name: string; description: string }[]; icon: Buffer }) {
  const { launch } = options;
  const manifest = {
    manifest_version: '0.2',
    name: 'imageflow',
    display_name: 'ImageFlow',
    version: options.version,
    description: 'Check, preview and edit the photo book open in ImageFlow.',
    long_description: 'Connects Claude to the ImageFlow app on this Mac. Keep ImageFlow open with agent access turned on. Edits go through ImageFlow with Undo.',
    author: { name: 'ImageFlow', url: 'https://github.com/wirhabenzeit/imageflow' },
    homepage: 'https://github.com/wirhabenzeit/imageflow',
    documentation: 'https://imageflow.uk/mcp',
    support: 'https://github.com/wirhabenzeit/imageflow/issues',
    repository: { type: 'git', url: 'https://github.com/wirhabenzeit/imageflow.git' },
    license: 'MIT',
    keywords: ['photo book', 'layout', 'design', 'macOS'],
    icon: 'icon.png',
    server: {
      type: 'binary',
      entry_point: 'server/imageflow-mcp.sh',
      mcp_config: { command: '/bin/sh', args: ['${__dirname}/server/imageflow-mcp.sh', launch.command, ...launch.args], env: launch.env },
    },
    tools: options.tools.map(({ name, description }) => ({ name, description })),
    compatibility: { platforms: ['darwin'] },
  };
  return zip([
    { name: 'manifest.json', data: Buffer.from(JSON.stringify(manifest, null, 2) + '\n') },
    { name: 'icon.png', data: options.icon },
    { name: 'server/imageflow-mcp.sh', data: Buffer.from(launcherScript), mode: 0o755 },
  ]);
}

/** Minimal stored (uncompressed) ZIP writer for the small extension bundle. */
export function zip(entries: { name: string; data: Buffer; mode?: number }[]) {
  const local: Buffer[] = [];
  const central: Buffer[] = [];
  let offset = 0;
  // 1980-01-01 00:00 in DOS format keeps the archive reproducible.
  const time = 0, date = (1 << 5) | 1;
  for (const entry of entries) {
    const name = Buffer.from(entry.name, 'utf8');
    const crc = crc32(entry.data);
    const header = Buffer.alloc(30);
    header.writeUInt32LE(0x04034b50, 0);
    header.writeUInt16LE(20, 4);
    header.writeUInt16LE(0x0800, 6); // UTF-8 names
    header.writeUInt16LE(0, 8); // stored
    header.writeUInt16LE(time, 10);
    header.writeUInt16LE(date, 12);
    header.writeUInt32LE(crc, 14);
    header.writeUInt32LE(entry.data.length, 18);
    header.writeUInt32LE(entry.data.length, 22);
    header.writeUInt16LE(name.length, 26);
    local.push(header, name, entry.data);
    const record = Buffer.alloc(46);
    record.writeUInt32LE(0x02014b50, 0);
    record.writeUInt16LE((3 << 8) | 20, 4); // made by Unix, so the external attributes carry file modes
    record.writeUInt16LE(20, 6);
    record.writeUInt16LE(0x0800, 8);
    record.writeUInt16LE(0, 10);
    record.writeUInt16LE(time, 12);
    record.writeUInt16LE(date, 14);
    record.writeUInt32LE(crc, 16);
    record.writeUInt32LE(entry.data.length, 20);
    record.writeUInt32LE(entry.data.length, 24);
    record.writeUInt16LE(name.length, 28);
    record.writeUInt32LE(((0o100000 | (entry.mode ?? 0o644)) << 16) >>> 0, 38);
    record.writeUInt32LE(offset, 42);
    central.push(record, name);
    offset += header.length + name.length + entry.data.length;
  }
  const directory = Buffer.concat(central);
  const end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50, 0);
  end.writeUInt16LE(entries.length, 8);
  end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(directory.length, 12);
  end.writeUInt32LE(offset, 16);
  return Buffer.concat([...local, directory, end]);
}

// ---- Registration through an agent's own CLI ----

function run(file: string, args: string[], timeout = 10000) {
  // A CLI installed through npm finds `node` beside itself; a GUI app's PATH does not include that folder.
  const env = { ...process.env, PATH: [dirname(file), process.env.PATH].filter(Boolean).join(delimiter) };
  return new Promise<string>((resolve, reject) => {
    const child = execFile(file, args, { env, timeout, maxBuffer: 1024 * 1024 }, (error, stdout, stderr) => {
      if (error) reject(new Error((stderr || stdout || error.message).trim()));
      else resolve(stdout);
    });
    // Nothing is ever typed: a program that reads its input gets the end of it instead of waiting out the timeout.
    child.stdin?.end();
  });
}

/** Looks for `names` on the user's login-shell PATH, which a GUI app does not inherit, starting that shell once. */
async function onShellPath(...names: string[]) {
  const shell = process.env.SHELL || '/bin/zsh';
  // `true` keeps the paths of the names that are there when the last one is not.
  const script = [...names.map((name) => 'command -v ' + name), 'true'].join('; ');
  const resolved = await run(shell, ['-lc', script], 5000).catch(() => '');
  // A login file may print lines of its own.
  return resolved.split('\n').map((line) => line.trim()).filter((path) => path.startsWith('/') && names.includes(basename(path)));
}

/** The first candidate that answers `--version`, with at least the version `minimum` when one is given. */
async function working(candidates: string[], minimum?: string) {
  const tried = new Set<string>();
  for (const path of candidates) {
    try {
      await access(path, constants.X_OK);
      // The PATH often holds one of the installer's folders, or a link into it.
      const file = await realpath(path);
      if (tried.has(file)) continue;
      tried.add(file);
      const version = await run(path, ['--version'], 5000);
      const [, number, prerelease] = /(\d+\.\d+\.\d+)(-[\w.-]+)?/.exec(version) ?? [];
      // A pre-release of the minimum itself comes before it.
      if (minimum && !(number && number.localeCompare(minimum, undefined, { numeric: true }) >= (prerelease ? 1 : 0))) continue;
      return path;
    } catch { /* try the next candidate */ }
  }
  return undefined;
}

const bundledCodex = 'ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex';

/** The ChatGPT desktop app ships the Codex CLI. Otherwise look for `codex` on the PATH. */
export async function findCodex(candidates?: string[]) {
  return working(candidates ?? [join('/Applications', bundledCodex), join(homedir(), 'Applications', bundledCodex), ...await onShellPath('codex')]);
}

export async function findClaudeCode(candidates?: string[]) {
  // The native installer's location also covers shells that add it to PATH only when interactive.
  return working(candidates ?? [...await onShellPath('claude'), join(homedir(), '.local/bin/claude')]);
}

/** The command-line agents whose rows show only when they are there: each one's command, the folders its installer
 * uses, which the login shell's PATH may lack, and the earliest version whose `mcp add` works. */
const commandLine: Record<McpCommandAgent, { command: string; folders: string[]; minimum: string }> = {
  // The install script's folder is on PATH only in interactive shells. OpenCode 1 has another config shape.
  opencode: { command: 'opencode', folders: ['.opencode/bin'], minimum: '2.0.0' },
  // Pi has MCP since 1.0. An earlier one takes `mcp add` for a prompt and sends it to its model.
  pi: { command: 'pi', folders: ['.local/bin', '.pi/agent/bin'], minimum: '1.0.0' },
  // `mcp add` came in 1.1.16, and 1.5.22 reads a `--` before the server's command correctly.
  antigravity: { command: 'agy', folders: ['.local/bin'], minimum: '1.5.22' },
};

function commandCandidates(agent: McpCommandAgent, onPath: string[]) {
  const { command, folders } = commandLine[agent];
  return [...onPath.filter((path) => basename(path) === command), ...folders.map((folder) => join(homedir(), folder, command))];
}

export async function findCommand(agent: McpCommandAgent, candidates?: string[]) {
  const { command, minimum } = commandLine[agent];
  return working(candidates ?? commandCandidates(agent, await onShellPath(command)), minimum);
}

/** Which command-line agents are on this Mac. */
export async function foundCommands() {
  const agents = Object.keys(commandLine) as McpCommandAgent[];
  const onPath = await onShellPath(...agents.map((agent) => commandLine[agent].command));
  const paths = await Promise.all(agents.map((agent) => findCommand(agent, commandCandidates(agent, onPath))));
  return agents.filter((_, index) => paths[index]);
}

/** Writes `[mcp_servers.imageflow]` through the Codex CLI, replacing an earlier ImageFlow entry. */
export async function addToCodex(codex: string, launch: McpLaunch) {
  await run(codex, ['mcp', 'add', 'imageflow', ...envFlags(launch), '--', launch.command, ...launch.args]);
}

/** Registers ImageFlow for the user in Claude Code. `mcp add` refuses an existing name, so an earlier entry goes first.
 * The name precedes `-e`, which otherwise reads it as another variable. */
export async function addToClaudeCode(claude: string, launch: McpLaunch) {
  const env = Object.entries(launch.env).flatMap(([key, value]) => ['-e', key + '=' + value]);
  await run(claude, ['mcp', 'remove', '--scope', 'user', 'imageflow']).catch(() => {});
  await run(claude, ['mcp', 'add', '--scope', 'user', 'imageflow', ...env, '--', launch.command, ...launch.args]);
}

const envFlags = (launch: McpLaunch) => Object.entries(launch.env).flatMap(([key, value]) => ['--env', key + '=' + value]);

/** Registers ImageFlow for the user in OpenCode. `mcp add` replaces an entry of the same name. With both config files
 * there it writes `opencode.json`, while an entry in `opencode.jsonc` still overrides that, so this says so. */
export async function addToOpenCode(opencode: string, launch: McpLaunch, home = homedir()) {
  await run(opencode, ['mcp', 'add', '--global', 'imageflow', ...envFlags(launch), '--', launch.command, ...launch.args]);
  const overriding = await openCodeEntry(home, 'opencode.jsonc');
  if (overriding && openCodeState(overriding, launch) !== 'added') {
    throw new Error('OpenCode still uses the ImageFlow entry in ~/.config/opencode/opencode.jsonc. Remove that entry, then add ImageFlow again.');
  }
}

/** Registers ImageFlow for the user in Pi, its default scope. `mcp add` replaces an entry of the same name. */
export async function addToPi(pi: string, launch: McpLaunch) {
  await run(pi, ['mcp', 'add', 'imageflow', ...envFlags(launch), '--', launch.command, ...launch.args]);
}

/** Registers ImageFlow for the user in Antigravity. `mcp add` updates an entry of the same name and turns it on.
 * Its flags precede the name. */
export async function addToAntigravity(agy: string, launch: McpLaunch) {
  await run(agy, ['mcp', 'add', ...envFlags(launch), 'imageflow', '--', launch.command, ...launch.args]);
}

// ---- What is already set up ----

/** The string values of a TOML excerpt, outside comments. Whole values, because one app path can contain another. */
function tomlStrings(text: string) {
  return (text.match(/"(?:[^"\\\n]|\\.)*"|'[^'\n]*'|#.*/g) ?? []).flatMap((token) => {
    if (token.startsWith('#')) return [];
    if (token.startsWith("'")) return [token.slice(1, -1)];
    try { return [JSON.parse(token) as string]; } catch { return []; }
  });
}

const readText = (path: string) => readFile(path, 'utf8').catch(() => '');
const readJson = async (path: string) => {
  try { return JSON.parse(await readText(path)); } catch { return undefined; }
};

/** OpenCode's config may have comments and trailing commas. Strings are matched first, so their content stays. */
const readJsonc = async (path: string) => {
  const text = (await readText(path)).replace(
    /("(?:[^"\\\n]|\\.)*")|\/\/[^\n]*|\/\*[\s\S]*?\*\/|,(?=(?:\s|\/\/[^\n]*\n|\/\*[\s\S]*?\*\/)*[}\]])/g,
    (_, string?: string) => string ?? '');
  try { return JSON.parse(text); } catch { return undefined; }
};

const openCodeEntry = async (home: string, file: string) => (await readJsonc(join(home, '.config/opencode', file)))?.mcp?.servers?.imageflow;

/** Whether an entry's command and arguments start this copy of ImageFlow. */
const startsThis = (launch: McpLaunch, args: unknown) => Array.isArray(args) && [launch.command, ...launch.args].every((part) => args.includes(part));

// The entry's command holds the executable and its arguments.
const openCodeState = (entry: { command?: unknown; disabled?: unknown }, launch: McpLaunch) =>
  !startsThis(launch, entry.command) ? 'outdated' : entry.disabled === true ? 'off' : 'added';

/** Reads each agent app's own files. An entry that starts another copy of ImageFlow counts as outdated. */
export async function installedAgents(launch: McpLaunch, folders: { home: string; appData: string }) {
  const current = (args: unknown) => startsThis(launch, args);
  const installed: McpInstalled = {};

  const desktop = join(folders.appData, 'Claude');
  const id = 'local.mcpb.imageflow.imageflow';
  const manifest = await readJson(join(desktop, 'Claude Extensions', id, 'manifest.json'));
  if (manifest) {
    const extension = await readJson(join(desktop, 'Claude Extensions Settings', id + '.json'));
    installed.claude = !current(manifest.server?.mcp_config?.args) ? 'outdated' : extension?.isEnabled === false ? 'off' : 'added';
  }

  const toml = await readText(join(folders.home, '.codex/config.toml'));
  const section = /^\[mcp_servers\.imageflow\][^\n]*\n((?:(?!\[).*(?:\n|$))*)/m.exec(toml)?.[1];
  if (section !== undefined) installed.codex = current(tomlStrings(section)) ? 'added' : 'outdated';

  const server = (await readJson(join(folders.home, '.claude.json')))?.mcpServers?.imageflow;
  if (server) installed['claude-code'] = current([server.command, ...Array.isArray(server.args) ? server.args : []]) ? 'added' : 'outdated';
  else {
    const plugins = (await readJson(join(folders.home, '.claude/plugins/installed_plugins.json')))?.plugins;
    const enabled = (await readJson(join(folders.home, '.claude/settings.json')))?.enabledPlugins;
    const installs: unknown = plugins?.['imageflow@imageflow'];
    // A plugin installed for one project leaves Claude Code without ImageFlow everywhere else.
    const everywhere = Array.isArray(installs) && installs.some((install) => install?.scope !== 'project' && install?.scope !== 'local');
    if (everywhere && enabled?.['imageflow@imageflow'] !== false) installed['claude-code'] = 'plugin';
  }

  // `opencode.jsonc` overrides `opencode.json`.
  const opencode = await openCodeEntry(folders.home, 'opencode.jsonc') ?? await openCodeEntry(folders.home, 'opencode.json');
  if (opencode) installed.opencode = openCodeState(opencode, launch);

  // Pi and Antigravity keep `mcpServers` entries alike, and each has its own way to turn one off.
  for (const [target, file, off] of [['pi', '.pi/agent/mcp.json', (entry: any) => entry.enabled === false],
    ['antigravity', '.gemini/config/mcp_config.json', (entry: any) => entry.disabled === true]] as const) {
    const entry = (await readJson(join(folders.home, file)))?.mcpServers?.imageflow;
    if (entry) installed[target] = !current([entry.command, ...Array.isArray(entry.args) ? entry.args : []]) ? 'outdated' : off(entry) ? 'off' : 'added';
  }
  return installed;
}
