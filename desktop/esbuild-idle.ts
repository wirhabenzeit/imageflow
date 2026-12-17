// esbuild's Node API keeps a long-lived child process for the whole session once any API is called. Builds here are
// short and rare (a book load or a dependency rebuild), so that service is stopped once nothing has used it for a
// while: after the idle delay, when no call is in flight and no long-lived context() exists. esbuild 0.28 starts the
// service again transparently on the next build/transform/context call after stop().
//
// Every esbuild call in desktop/ goes through this module. The esbuild module is imported on first use (not at module
// load) so the executable path is still read after main.ts sets ESBUILD_BINARY_PATH.
import type { BuildContext, BuildOptions, BuildResult, TransformOptions, TransformResult } from 'esbuild';

const defaultIdleMs = 30_000;
// Node's setTimeout clamps values above 2^31 - 1 ms (~24.8 days) down to 1 ms; cap finite overrides here.
const maxTimerMs = 2_147_483_647;
type Esbuild = typeof import('esbuild');

let loaded: Esbuild | undefined;
let active = 0;
let contexts = 0;
let serviceUsed = false;
let timer: ReturnType<typeof setTimeout> | undefined;
let stopping: Promise<void> | undefined;

/**
 * How long esbuild may stay idle before its service is stopped. `IMAGEFLOW_ESBUILD_IDLE_MS` shortens or lengthens it;
 * `off` or `Infinity` disables the idle stop.
 */
export function esbuildIdleMs() {
  const raw = process.env.IMAGEFLOW_ESBUILD_IDLE_MS;
  if (raw === undefined) return defaultIdleMs;
  const trimmed = raw.trim();
  if (trimmed === '') return defaultIdleMs;
  if (trimmed.toLowerCase() === 'off') return Number.POSITIVE_INFINITY;
  const parsed = Number(trimmed);
  if (parsed === Number.POSITIVE_INFINITY) return Number.POSITIVE_INFINITY;
  return Number.isFinite(parsed) && parsed >= 0 ? Math.min(parsed, maxTimerMs) : defaultIdleMs;
}

function cancelIdleStop() {
  if (timer !== undefined) {
    clearTimeout(timer);
    timer = undefined;
  }
}

function scheduleIdleStop() {
  if (timer !== undefined || active > 0 || contexts > 0 || !serviceUsed || !loaded) return;
  const delay = esbuildIdleMs();
  if (!Number.isFinite(delay)) return;
  timer = setTimeout(stopWhenIdle, delay);
  // Like esbuild's own child process, the idle timer must not keep a process alive by itself.
  timer.unref?.();
}

function stopWhenIdle() {
  timer = undefined;
  // A build or context created since the timer was set cancels the stop; never stop while work is in flight.
  if (active > 0 || contexts > 0 || !serviceUsed || !loaded) return;
  serviceUsed = false;
  let stopped: Promise<void>;
  try {
    stopped = Promise.resolve(loaded.stop());
  } catch {
    stopped = Promise.resolve();
  }
  const pending = stopped.catch(() => {});
  stopping = pending;
  void pending.finally(() => {
    if (stopping === pending) stopping = undefined;
    // A call that arrived while stop was still settling may have left nothing to wait for it.
    scheduleIdleStop();
  });
}

async function track<T>(call: (esbuild: Esbuild) => Promise<T>): Promise<T> {
  cancelIdleStop();
  active++;
  try {
    if (stopping) await stopping;
    const esbuild = loaded ??= await import('esbuild');
    serviceUsed = true;
    return await call(esbuild);
  } finally {
    active--;
    if (active === 0) scheduleIdleStop();
  }
}

export function esbuildBuild<T extends BuildOptions>(options: T): Promise<BuildResult<T>> {
  return track((esbuild) => (esbuild.build as (options: BuildOptions) => Promise<BuildResult>)(options) as Promise<BuildResult<T>>);
}

export function esbuildTransform<T extends TransformOptions>(input: string | Uint8Array, options?: T): Promise<TransformResult<T>> {
  return track((esbuild) => (esbuild.transform as (input: string | Uint8Array, options?: TransformOptions) => Promise<TransformResult>)(input, options) as Promise<TransformResult<T>>);
}

/**
 * A long-lived esbuild context (watch mode or incremental rebuilds) keeps the service alive while it exists: contexts
 * hold state in the esbuild child, so stopping the service would break them. Disposing the context lets the idle stop
 * run again. Calls on the context are tracked as in-flight work like build() and transform().
 */
export async function esbuildContext<T extends BuildOptions>(options: T): Promise<BuildContext<T>> {
  return track(async (esbuild) => {
    const context = await (esbuild.context as (options: BuildOptions) => Promise<BuildContext>)(options) as BuildContext<T>;
    contexts++;
    let disposing: Promise<void> | undefined;
    return {
      rebuild: () => track(() => context.rebuild()),
      watch: (watchOptions) => track(() => context.watch(watchOptions)),
      serve: (serveOptions) => track(() => context.serve(serveOptions)),
      cancel: () => track(() => context.cancel()),
      dispose: () => {
        disposing ??= (async () => {
          try {
            await track(() => context.dispose());
          } finally {
            contexts--;
            scheduleIdleStop();
          }
        })();
        return disposing;
      },
    };
  });
}
