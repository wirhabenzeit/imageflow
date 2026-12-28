import { useEffect } from 'react';
import type { SheetHost } from './host';

/** `announce`: once the editor answers what the app asks, the app may ask. */
export function SheetEditor({ host, announce }: { host: SheetHost; announce: () => void }) {
  void host;
  useEffect(announce, [announce]);
  return <main className="studio sheet-editor" />;
}
