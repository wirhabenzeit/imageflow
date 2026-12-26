import { join } from 'node:path';

/** What mac/run.mjs starts the app with, but for the book. */
export function appArguments({ work, root, webkit, swiftDocument, editPath, statePath, node = process.execPath }) {
  return ['--work', work,
    ...(swiftDocument ? [] : ['--document-service', '--node', node, '--service', join(root, 'mac/service/worker.mjs')]),
    ...(webkit ? [] : ['--use-mock-keychain', '--disable-background-networking']),
    ...(swiftDocument && statePath ? ['--state', statePath] : []),
    // Not `--user-data`: by the user's folder the app sees which books ImageFlow 1.0 has open, also those of File > Open.
    ...(swiftDocument && !editPath ? ['--copies', join(work, 'copies'), '--settings', join(work, 'settings')] : [])];
}
