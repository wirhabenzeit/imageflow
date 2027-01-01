import { z } from 'zod';
import catalog from '../mac/Tests/AgentsTests/Fixtures/mcp-catalog.json';

const { inputSchema } = catalog.tools.find(({ name }) => name === 'apply_book_changes')!;
/** An operation of a batch, as the app takes it from agents and from its pages: from the list of tools, which mac/Sources/Agents writes. The rules between fields are not in it. */
export const commandSchema = z.fromJSONSchema({ ...(inputSchema.properties as Record<string, { items?: object }>).operations.items, $defs: inputSchema.$defs } as Parameters<typeof z.fromJSONSchema>[0]);
