import { fromJsonSchema, McpServer } from '@modelcontextprotocol/server';
import type { CallToolResult, JSONObject, JsonSchemaValidator, RegisteredTool } from '@modelcontextprotocol/server';
import { serveStdio, StdioServerTransport } from '@modelcontextprotocol/server/stdio';
import { join, resolve } from 'node:path';
import { mcpCatalog, mcpErrorCode, mcpLimits } from '../src/mcp-contract';
import type { McpCatalogTool, McpToolName } from '../src/mcp-contract';
import { McpAppClient, McpConnectionError } from './mcp-connection';
import { bridgeSkills } from './mcp-skills';

declare const __IMAGEFLOW_VERSION__: string | undefined;
const version = typeof __IMAGEFLOW_VERSION__ === 'string' ? __IMAGEFLOW_VERSION__ : '0.0.0';

// A result is an MCP error exactly when the call failed, and then it carries error: { code, message }. A check or an
// inspection that ran and found problems in the book says so with state and diagnostics, and is a successful call.
function toolResult(result: Record<string, unknown>): CallToolResult {
  const { image, ...metadata } = result;
  const failure = typeof result.error === 'object' && result.error !== null ? result.error as { code?: unknown } : undefined;
  if (failure) metadata.error = { ...failure, ...(typeof failure.code === 'string' ? { code: mcpErrorCode(failure.code) } : {}) };
  const artwork = image as { data?: unknown; mimeType?: unknown } | undefined;
  const content: CallToolResult['content'] = [];
  if (artwork && typeof artwork.data === 'string' && (artwork.mimeType === 'image/png' || artwork.mimeType === 'image/jpeg')) {
    const { data, ...details } = artwork;
    metadata.image = details;
    content.push({ type: 'image', data, mimeType: artwork.mimeType });
  } else if (image !== undefined) metadata.image = image;
  content.unshift({ type: 'text', text: JSON.stringify(metadata) });
  const reply = {
    content,
    structuredContent: metadata as JSONObject,
    ...(failure ? { isError: true } : {}),
  };
  // Include the text/structured metadata copies in the emitted payload budget.
  if (Buffer.byteLength(JSON.stringify(reply)) > mcpLimits.responseBytes - 1024) {
    return errorResult(new McpConnectionError('PAYLOAD_TOO_LARGE', 'The ImageFlow result exceeds 8 MiB. Request fewer results, fewer source files, or a smaller image.'));
  }
  return reply;
}

function errorResult(error: unknown): CallToolResult {
  return toolResult({ state: 'error', error: {
    code: error instanceof McpConnectionError ? error.code : 'BRIDGE_ERROR',
    message: error instanceof Error ? error.message : 'The ImageFlow request failed.',
  } });
}

async function start() {
  const args = process.argv.slice(2);
  if (args.length !== 2 || args[0] !== '--connection' || !args[1]) {
    throw new Error('Usage: node mcp-bridge.cjs --connection <ImageFlow connection file>');
  }
  const descriptorPath = resolve(args[1]);
  // The app's own skills, which desktop staging puts beside the bridge (outside app.asar in a package).
  const skills = await bridgeSkills(join(__dirname, 'skills'));
  const handle = serveStdio(() => {
    const server = new McpServer({ name: 'imageflow', version }, {
      instructions: 'ImageFlow edits photo books that are open in the ImageFlow app. Call list_projects for a book handle, then get_authoring_context; ' +
        'its topics list the template API reference, and docs: ["authoring-workflow"] explains the order of work. Edit template files with ' +
        'workspace tools, save project data with apply_project_changes, and verify every edit with check_book. ' +
        'At most ' + mcpLimits.callsPerClient + ' calls run at once per connection; a further call returns CONNECTION_BUSY, so send checks and previews in batches of ' + mcpLimits.callsPerClient + ' or fewer.',
    });
    // Tools are served as the running app describes them (mcpCatalog), falling back to this bridge's own copy: a
    // bridge started before an app update keeps running old code, and would otherwise reject new tools and arguments.
    const registered = new Map<string, { tool: RegisteredTool; schema: string }>();
    const register = (tool: McpCatalogTool) => {
      const schema = JSON.stringify([tool.title, tool.description, tool.readOnly, tool.input, tool.output]);
      const existing = registered.get(tool.name);
      if (existing?.schema === schema) return false;
      existing?.tool.remove();
      registered.set(tool.name, { schema, tool: server.registerTool(tool.name, {
        title: tool.title,
        description: tool.description,
        // Advertise the live app's schema, and let the app validate inputs with its discriminated Zod schemas.
        // The SDK's JSON Schema validator reports errors from every union branch, including unrelated commands.
        inputSchema: fromJsonSchema<Record<string, unknown>>(tool.input as Parameters<typeof fromJsonSchema>[0], {
          getValidator<T>(): JsonSchemaValidator<T> {
            return (input) => ({ valid: true, data: input as T, errorMessage: undefined });
          },
        }),
        outputSchema: fromJsonSchema<Record<string, unknown>>(tool.output as Parameters<typeof fromJsonSchema>[0]),
        annotations: { title: tool.title, readOnlyHint: tool.readOnly, destructiveHint: !tool.readOnly, idempotentHint: true, openWorldHint: false },
      }, async (args, context) => {
        try { return toolResult(await app.call(tool.name as McpToolName, args, context.mcpReq.signal)); }
        catch (error) { return errorResult(error); }
      }) });
      return true;
    };
    const adopt = (tools: McpCatalogTool[]) => {
      let changed = false;
      for (const tool of tools) changed = register(tool) || changed;
      for (const [name, entry] of registered) {
        if (tools.some((tool) => tool.name === name)) continue;
        entry.tool.remove();
        registered.delete(name);
        changed = true;
      }
      if (changed && server.isConnected()) server.sendToolListChanged();
    };
    const app = new McpAppClient(descriptorPath, () => server.server.getClientVersion()?.name ?? 'MCP client',
      { version, adopt: (tools) => { void skills?.reload(); adopt(tools); } });
    server.server.oninitialized = () => { void app.connect().catch(() => {}); };
    server.server.onclose = () => app.close();
    adopt(mcpCatalog());
    skills?.attach(server);
    return server;
  }, {
    transport: new StdioServerTransport(process.stdin, process.stdout, { maxBufferSize: mcpLimits.requestBytes }),
    onerror: (error) => console.error(error.message),
  });
  process.once('SIGTERM', () => { void handle.close(); });
  process.once('SIGINT', () => { void handle.close(); });
}

start().catch((error: unknown) => {
  console.error(error instanceof Error ? error.message : 'ImageFlow MCP bridge failed to start.');
  process.exitCode = 1;
});
