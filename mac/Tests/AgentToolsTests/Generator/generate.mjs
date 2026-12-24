// Writes the calls the Swift tests repeat, with what the Electron app's service answers to them:
//
//   node mac/Tests/AgentToolsTests/Generator/generate.mjs [--check]
import { build } from 'esbuild';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const outfile = fileURLToPath(new URL('../../../../.build/agent-goldens/tools.mjs', import.meta.url));
await build({ entryPoints: [fileURLToPath(new URL('main.ts', import.meta.url))], outfile, bundle: true, platform: 'node', format: 'esm', packages: 'external', logLevel: 'warning' });
process.exit(spawnSync(process.execPath, [outfile, ...process.argv.slice(2)], { stdio: 'inherit', cwd: fileURLToPath(new URL('../../../../', import.meta.url)) }).status ?? 1);
