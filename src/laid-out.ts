export interface LayoutHost {
  width(): number;
  hidden(): boolean;
  onVisibility(listener: () => void): () => void;
  onResize(listener: () => void): () => void;
}

/**
 * Waits until a render frame has a non-zero layout width (#235).
 *
 * A frame of the editor runs in a process of its own and gets its size from the editor shortly after it starts; until
 * then every box measures 0 × 0 and would fail with "has no area". While the frame is hidden (macOS reports a covered,
 * throttled window as hidden and Chromium gives new cross-origin frames 0 × 0 until shown), wait for either a non-zero
 * width or becoming visible instead of timing out into a false error. Once visible, wait at most `timeoutMs` so a frame
 * that really has no width still renders and reports what it finds.
 */
export async function waitForLayoutWidth(host: LayoutHost, timeoutMs = 10_000, pollMs = 20): Promise<void> {
  if (host.width() > 0) return;
  await new Promise<void>((resolve) => {
    let timer: ReturnType<typeof setTimeout> | undefined;
    let poll: ReturnType<typeof setInterval> | undefined;
    let finished = false;
    let offVisibility: (() => void) | undefined;
    let offResize: (() => void) | undefined;
    const stopTimers = () => {
      if (timer !== undefined) { clearTimeout(timer); timer = undefined; }
      if (poll !== undefined) { clearInterval(poll); poll = undefined; }
    };
    const done = () => {
      if (finished) return;
      finished = true;
      stopTimers();
      offResize?.();
      offVisibility?.();
      resolve();
    };
    const armVisible = () => {
      if (host.hidden()) return;
      timer ??= setTimeout(done, timeoutMs);
      poll ??= setInterval(check, pollMs);
    };
    const check = () => {
      if (host.width() > 0) { done(); return; }
      armVisible();
    };
    const onVisibility = () => {
      if (host.hidden()) stopTimers();
      else check();
    };
    offResize = host.onResize(check);
    offVisibility = host.onVisibility(onVisibility);
    check();
  });
}
