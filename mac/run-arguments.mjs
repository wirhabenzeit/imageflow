import { join } from 'node:path';

/** What mac/run.mjs starts the app with, but for the book. */
export function appArguments({ work, editPath, statePath }) {
  return ['--work', work, '--use-mock-keychain', '--disable-background-networking',
    ...(statePath ? ['--state', statePath] : []),
    // Not `--user-data`: by the user's folder the app sees which books ImageFlow 1.0 has open, also those of File > Open.
    ...(editPath ? [] : ['--copies', join(work, 'copies'), '--settings', join(work, 'settings')])];
}
