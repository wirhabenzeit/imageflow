import { extname } from 'node:path';
import type { AppIntegration } from './integration';
import { obsidian } from './obsidian';

export type { AppIntegration } from './integration';

/** Every app integration of this build. A new one is a file in this folder and an entry here. */
const integrations: readonly AppIntegration[] = [obsidian];

/** The integration with an ID, as `SourceStatus.openIn` names it. */
export const integrationById = (id: string) => integrations.find((integration) => integration.id === id);

/** The app that owns a file, or undefined: the first integration that claims it. One that fails claims nothing. */
export async function integrationFor(file: string): Promise<AppIntegration | undefined> {
  const extension = extname(file).toLowerCase();
  for (const integration of integrations) {
    if (integration.extensions.includes(extension) && await integration.claims(file).catch(() => false)) return integration;
  }
}
