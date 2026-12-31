import { mkdir, readFile, rm, writeFile } from 'node:fs/promises';
import { dirname, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import { nativeInput, nativeToolSchemas } from './mcp-contract-native.mjs';
import { rulesFor, swiftFor } from './mcp-contract-swift.mjs';

// The agent interface (src/mcp-contract.ts, src/mcp-results.ts) for the native app: what `tools/list` and `initialize`
// answer, the rules arguments are checked by, and the Swift types of arguments and results. The files are checked in;
// `npm run build`, mac/build.sh and tests/mac-agent-contract.test.ts fail while one is out of date (`--check`).
// Bundled into a file of this process, inside the checkout, where the packages are found.
const outfile = resolve('.build/mcp-contract-' + process.pid + '.mjs');
await build({ bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile, stdin: { resolveDir: 'src', loader: 'ts',
  contents: "export * from './mcp-contract'; export { projectOperationSchema } from './project-operations'; export { contextCapabilities, contextGuide } from './authoring-context'; export { docTopics } from './doc-topics';" } });
const contract = await import(pathToFileURL(outfile).href).finally(() => rm(outfile, { force: true }));
const { contextCapabilities, contextGuide, docTopics, mcpAnnotations, mcpCatalog, mcpFormerToolNames, mcpInstructions, mcpOutputSchemas, mcpToolSchemas, projectOperationSchema } = contract;

// As the Electron app's MCP server lists them, in the order of its keys, with what the native app adds (scripts/mcp-contract-native.mjs).
const tools = mcpCatalog().map((tool) => ({ name: tool.name, title: tool.title, description: tool.description, inputSchema: { type: 'object', ...nativeInput(tool.name, tool.input) },
  annotations: mcpAnnotations(tool), outputSchema: tool.output }));
const toolSchemas = nativeToolSchemas(mcpToolSchemas);
const ordered = (schemas) => Object.fromEntries(tools.map(({ name }) => [name, schemas[name]]));

const folder = 'mac/Sources/Agents/';
for (const [path, text] of [
  [folder + 'Resources/mcp-catalog.json', JSON.stringify({ instructions: mcpInstructions, tools }, null, 1) + '\n'],
  [folder + 'Resources/mcp-rules.json', rulesFor(ordered(toolSchemas), mcpFormerToolNames)],
  // What `get_authoring_context` says of ImageFlow itself.
  [folder + 'Resources/mcp-context.json', JSON.stringify({ guide: contextGuide, capabilities: contextCapabilities, topics: docTopics }, null, 1) + '\n'],
  // The commands of a batch stay JSON: ImageFlowBookCore reads them in that form.
  [folder + 'AgentContract.generated.swift', swiftFor({ inputs: ordered(toolSchemas), outputs: ordered(mcpOutputSchemas), raw: new Set([projectOperationSchema]) })],
]) {
  if (process.argv.includes('--check')) {
    if (await readFile(path, 'utf8').catch(() => '') !== text) {
      console.error(path + ' is out of date with src/mcp-contract.ts, src/mcp-results.ts, src/authoring-context.ts or docs/template-api/topics.json. Run `npm run generate:mcp-contract` and commit the result.');
      process.exit(1);
    }
  } else {
    await mkdir(dirname(path), { recursive: true });
    await writeFile(path, text);
  }
}
