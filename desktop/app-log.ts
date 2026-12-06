import { appendFile, mkdir, rename, stat } from 'node:fs/promises';
import { join } from 'node:path';
import { describeFailure } from './sync-log';

/**
 * The app log (`~/Library/Logs/ImageFlow/app.log`, next to the sync log): how ImageFlow quits and restarts for an update,
 * step by step with how long each took, and what it refused while it was quitting. A quit that never finishes leaves the
 * app running, refusing to open books with "ImageFlow is closing."; this says which step it was waiting for. It holds no
 * book content and is never sent anywhere.
 */
let folder: string | undefined;
/** Where the log goes. Without this nothing is written (tests, and before the app is ready). */
export function configureAppLog(target: string | undefined) { folder = target; }

/** The largest log before it starts again; the one before it is kept as `app.1.log`. */
const maximumBytes = 500_000;
let writing: Promise<void> = Promise.resolve();
/** Appends one line, with the time. Writes are queued, in order, and never fail the caller. */
export function appLog(text: string) {
  const target = folder;
  if (!target) return;
  const line = new Date().toISOString() + ' ' + text.replace(/\s+/g, ' ') + '\n';
  writing = writing.then(async () => {
    const file = join(target, 'app.log');
    await mkdir(target, { recursive: true });
    const size = (await stat(file).catch(() => undefined))?.size ?? 0;
    if (size + line.length > maximumBytes) await rename(file, join(target, 'app.1.log')).catch(() => {});
    await appendFile(file, line);
  }).catch(() => {});
}
/** Resolves once every line logged so far is written: the last lines before the process exits. */
export const appLogWritten = () => writing;

/**
 * Runs one step of a longer task (`task`: quit, update), logging when it starts and how it ended, so a step that never
 * ends is the last line of the log.
 */
export async function loggedStep<T>(task: string, step: string, run: () => Promise<T> | T): Promise<T> {
  const started = performance.now();
  appLog(task + ': ' + step + ' …');
  const took = () => ((performance.now() - started) / 1000).toFixed(2) + 's';
  try {
    const result = await run();
    appLog(task + ': ' + step + ' done in ' + took());
    return result;
  } catch (error) {
    appLog(task + ': ' + step + ' ' + describeFailure(error) + ' after ' + took());
    throw error;
  }
}
