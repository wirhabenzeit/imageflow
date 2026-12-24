// Writes the cases the Swift tests replay, from the Zod schemas of src/mcp-contract.ts:
//
//   node mac/Tests/AgentsTests/Generator/generate.mjs
//
// tests/mac-agent-contract.test.ts fails while a file in Fixtures/ is not what this writes.
import { build } from 'esbuild';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const outfile = fileURLToPath(new URL('../../../../.build/agent-goldens/generate.mjs', import.meta.url));
await build({ entryPoints: [fileURLToPath(new URL('main.ts', import.meta.url))], outfile, bundle: true, platform: 'node', format: 'esm', packages: 'external', logLevel: 'warning' });
process.exit(spawnSync(process.execPath, [outfile], { stdio: 'inherit', cwd: fileURLToPath(new URL('../../../../', import.meta.url)) }).status ?? 1);
