import { useEffect, useState } from 'react';
import type { DesktopApi } from './desktop';
import type { UpdateState } from './updates';

/** The app's update state in a window: asked once, then followed as it changes. */
export function useUpdateState(api?: DesktopApi) {
  const [update, setUpdate] = useState<UpdateState>();
  useEffect(() => {
    if (!api) return;
    let active = true, changed = false;
    const stop = api.onUpdateChanged((state) => { changed = true; setUpdate(state); });
    void api.updateState().then((state) => { if (active && !changed) setUpdate(state); });
    return () => { active = false; stop(); };
  }, [api]);
  return update;
}

/**
 * What the library's Update action is called for a book a newer ImageFlow synced: with an update downloaded it
 * restarts the app at once, otherwise it opens Settings and checks for one.
 */
export const libraryUpdateLabel = (update?: UpdateState) => update?.status === 'ready' ? 'Restart to Update' : 'Update ImageFlow…';
