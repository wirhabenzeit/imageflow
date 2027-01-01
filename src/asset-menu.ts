import type { ProjectSummary } from './book-summary';
import { sourceProvider } from './source-locations';
import type { SourceEntry } from './source-locations';

/** Whether Photos can show this source now: one of its photos that is neither gone nor out of ImageFlow's reach. */
export function showsInPhotos(summary: ProjectSummary, entry: SourceEntry) {
  const state = summary.sources?.[entry.key]?.state;
  return sourceProvider(entry) === 'photos' && !!state && state !== 'missing' && state !== 'denied';
}

/** Whether Lightroom Classic can show this source now: one of its photos that is neither offline nor gone from the catalog. */
export function showsInLightroom(summary: ProjectSummary, entry: SourceEntry) {
  const state = summary.sources?.[entry.key]?.state;
  return sourceProvider(entry) === 'lightroom' && !!state && state !== 'offline' && state !== 'missing';
}
