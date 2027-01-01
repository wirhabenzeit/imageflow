import type { Issue } from './render-status';
import type { SourceAway, SourceKind, SourceStatus } from './source-locations';
import { isUnavailableSource } from './source-diagnostics';
import { mirrorDay } from './mirror';

/**
 * Originals that are elsewhere (#308): a book that syncs is laid out from previews on a Mac without its originals, and
 * that is how it is meant to be, not a failure of each photo. What differs is how it is reported: every render still
 * says which boxes print without their original (`source-unavailable` errors with `away`), so exports mark and confirm
 * them as before; Book check and `check_book` sum them up into one finding per reason (mac/Sources/BookCheck/AwayOriginals.swift).
 */

/** What a text or file says that is shown and printed from its copy in the book (ADR 0015), after why its original cannot be read. */
export const mirrorNote = (mirrored: string | undefined) => 'Shown and printed from the copy in this book' + (mirrorDay(mirrored) ? ', read on ' + mirrorDay(mirrored) : '') + '.';

const suggestions: Record<SourceAway, string> = {
  'other-mac': 'Nothing needs to be done to edit the book. Print it on the Mac that has the originals, or have the user choose Locate Folder… in Book check if they are here too.',
  catalog: 'Nothing needs to be done to edit the book. To print it, have the user open the photos’ catalog in Lightroom Classic with the ImageFlow plugin connected.',
  photos: 'Nothing needs to be done to edit the book. To print it, use a Mac whose Photos library has the photos (the same iCloud Photos library), with ImageFlow allowed to read it in Settings → Sources and iCloud reachable.',
  'not-downloaded': 'Nothing needs to be done to edit the book. To print it, have the user choose File → Sync → Download Originals.',
  uploading: 'Nothing needs to be done to edit the book. Print it once the other Mac has uploaded the originals.',
  mirror: 'Nothing needs to be done: the copy in the book is the whole text or file as it was last read. If the original may have changed since, have the user reconnect its location or choose Locate… for it, or Copy into Book to edit it here.',
};
export const awaySuggestion = (away: SourceAway) => suggestions[away];

/**
 * Asset warnings without those of sources another finding already reports where they are placed: a photo is one
 * problem, not one per box and another as an asset. A source nothing reports on a page keeps its warning.
 */
export function withoutReported(warnings: readonly Issue[], errors: readonly Issue[]): Issue[] {
  const reported = new Set<string | undefined>(errors.filter(isUnavailableSource).flatMap(({ source, sourceKind }) => source && sourceKind ? [sourceKind + ':' + source] : []));
  return warnings.filter(({ code, source, sourceKind }) => code !== 'project-input' || !source || !reported.has(sourceKind + ':' + source));
}

/**
 * The unavailable sources of a book as asset warnings. A file has no warning of its own: the parameter it is assigned
 * to reports it, unless the file is read from its copy in the book, which no parameter reports. Nor has a preview that
 * is still loading.
 */
export function sourceWarnings(sources: Record<string, SourceStatus> | undefined): Issue[] {
  return Object.values(sources ?? {}).filter(({ problem, kind, pending, away }) => problem && !pending && (kind !== 'file' || away === 'mirror')).map((status): Issue => ({
    message: kindNames[status.kind] + ' ' + status.name + ' · ' + status.problem + (status.away === 'mirror' ? ' · ' + mirrorNote(status.mirrored) : ''), code: 'project-input', source: status.id, sourceKind: status.kind,
    state: status.state, problem: status.problem, ...(status.away ? { away: status.away } : {}),
    ...(status.away === 'mirror' && status.mirrored ? { details: { mirrored: status.mirrored } } : {}),
  })).sort((a, b) => a.message.localeCompare(b.message));
}
const kindNames: Record<SourceKind, string> = { photo: 'Photo', markdown: 'Text', file: 'File' };
