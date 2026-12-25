// The page and layout thumbnail renderers enable this. Each book window owns a bounded, in-memory cache shared by
// its render sessions, scoped by the host to the template's code and current network permissions.
export async function previewPictureUrl(base: string, identity: unknown) {
  const bytes = new TextEncoder().encode(JSON.stringify(identity));
  const digest = await crypto.subtle.digest('SHA-256', bytes);
  return base + Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, '0')).join('');
}

// The cache is in the app's memory, so its answers are quick; on a busy, slow Mac a large picture can still take a few
// seconds to pass between processes. Giving up after 1 s, as before, dropped pictures the cache had, so they were drawn
// again, which takes far longer (beta CI flakiness).
export async function readPreviewPicture(url: string, signal: AbortSignal) {
  try {
    const response = await fetch(url, { signal: AbortSignal.any([signal, AbortSignal.timeout(5000)]), cache: 'no-store' });
    return response.ok ? await response.blob() : undefined;
  } catch { return undefined; }
}

/**
 * Asks for all of `urls` at once, for a page that shows many pictures and has few of them: one after the other, each miss
 * takes a round trip. Returns what reads one of them, as `readPreviewPicture` does; only what is read is sent in full.
 */
export function askPreviewPictures(urls: (string | undefined)[], signal: AbortSignal) {
  const asked = new Map(urls.filter((url) => url !== undefined).map((url) => {
    const unwanted = new AbortController();
    const answer = fetch(url, { signal: AbortSignal.any([signal, unwanted.signal, AbortSignal.timeout(5000)]), cache: 'no-store' }).catch(() => undefined);
    return [url, { answer, unwanted }] as const;
  }));
  return {
    async read(url: string) {
      const response = await asked.get(url)?.answer;
      asked.delete(url);
      try { return response?.ok ? await response.blob() : undefined; } catch { return undefined; }
    },
    /** The rest is not needed. */
    end() { for (const { unwanted } of asked.values()) unwanted.abort(); asked.clear(); },
  };
}

export async function savePreviewPicture(url: string, blob: Blob) {
  // Sent as bytes, not as a Blob: the native app's preview pages cannot read a Blob body (Chromium keeps it apart
  // from the request).
  try {
    await fetch(url, { method: 'PUT', body: await blob.arrayBuffer(), headers: { 'Content-Type': blob.type },
      signal: AbortSignal.timeout(10_000) });
  } catch { /* A cache miss must never break a picture. */ }
}
