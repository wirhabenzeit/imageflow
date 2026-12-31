import type { AuthoringDiagnostic } from './authoring';
import type { Issue } from './desktop';
import type { SourceAway, SourceKind, SourceStatus } from './source-locations';
import { isUnavailableSource } from './source-diagnostics';
import { mirrorDay } from './mirror';

/**
 * Originals that are elsewhere (#308): a book that syncs is laid out from previews on a Mac without its originals, and
 * that is how it is meant to be, not a failure of each photo. What differs is how it is reported: every render still
 * says which boxes print without their original (`source-unavailable` errors with `away`), so exports mark and confirm
 * them as before; the editor and `check_book` sum them up into one finding per reason, below.
 */

/** What a text or file says that is shown and printed from its copy in the book (ADR 0015), after why its original cannot be read. */
export const mirrorNote = (mirrored: string | undefined) => 'Shown and printed from the copy in this book' + (mirrorDay(mirrored) ? ', read on ' + mirrorDay(mirrored) : '') + '.';

/** The originals that are elsewhere for one reason: the photos, placed or not, and the boxes print needs them for. */
export type AwayNote = { away: SourceAway; sources: string[]; placed: Issue[];
  /** Of texts and files drawn from their copy in the book: how many of each, and when the oldest copy was read. */
  copies?: MirrorCopies };
export type MirrorCopies = { texts: number; files: number; oldest?: string };
const order: SourceAway[] = ['other-mac', 'catalog', 'photos', 'not-downloaded', 'uploading', 'mirror'];
/** The texts and files a note's findings name, each once, and the time of the oldest copy among them. */
export function mirrorCopies(issues: readonly Issue[]): MirrorCopies {
  const kinds = new Map<string, string>();
  for (const { source, sourceKind } of issues) if (source) kinds.set(sourceKind + ':' + source, sourceKind ?? '');
  const read = issues.flatMap(({ details }) => typeof details?.mirrored === 'string' ? [details.mirrored] : []).sort();
  const files = [...kinds.values()].filter((kind) => kind === 'file').length;
  return { texts: kinds.size - files, files, ...(read.length ? { oldest: read[0] } : {}) };
}
type Findings = { errors: readonly Issue[]; warnings: readonly Issue[] };

/** Findings without those of originals that are elsewhere, which become one note per reason. */
export function takeAway({ errors, warnings }: Findings): { errors: Issue[]; warnings: Issue[]; notes: AwayNote[] } {
  const away = [...errors, ...warnings].filter((issue) => issue.away);
  return {
    errors: errors.filter((issue) => !issue.away), warnings: warnings.filter((issue) => !issue.away),
    notes: order.flatMap((reason) => {
      const own = away.filter((issue) => issue.away === reason);
      return own.length ? [{ away: reason, sources: [...new Set(own.flatMap(({ source }) => source ?? []))],
        placed: own.filter((issue) => issue.spread || issue.cover), ...(reason === 'mirror' ? { copies: mirrorCopies(own) } : {}) }] : [];
    }),
  };
}

/** What a note says in one line: "216 originals are on another Mac. Needed for printing." */
export function awayText({ away, sources, copies }: Pick<AwayNote, 'away' | 'sources' | 'copies'>) {
  if (away === 'mirror') return mirrorText(copies ?? { texts: sources.length, files: 0 });
  const one = sources.length === 1;
  const subject = sources.length + (one ? ' original is ' : ' originals are ');
  // The app knows whether Lightroom Classic is connected and which catalog is open, and each photo says so. This is true for both.
  if (away === 'catalog') return subject + 'in a Lightroom catalog. Open that catalog in Lightroom Classic, with the ImageFlow plugin connected, to reach ' + (one ? 'it' : 'them') + '. Needed for printing.';
  return subject + { 'other-mac': 'on another Mac', photos: 'in Photos, but can’t be read on this Mac now', 'not-downloaded': 'not downloaded yet',
    uploading: 'still uploading from another Mac' }[away] + '. Needed for printing.';
}
/** "2 texts and 1 file are shown and printed from their copies in this book, the oldest read on 2 December 2026. Their originals can’t be read on this Mac now." */
function mirrorText({ texts, files, oldest }: MirrorCopies) {
  const counted = (n: number, word: string) => n ? [n + ' ' + word + (n === 1 ? '' : 's')] : [];
  const one = texts + files === 1;
  const day = mirrorDay(oldest);
  return [...counted(texts, 'text'), ...counted(files, 'file')].join(' and ') + (one ? ' is' : ' are') + ' shown and printed from ' + (one ? 'its copy' : 'their copies') + ' in this book' +
    (day ? one ? ', read on ' + day : ', the oldest read on ' + day : '') + '. ' + (one ? 'Its original' : 'Their originals') + ' can’t be read on this Mac now.';
}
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
 * An authoring check's finding for each reason: one, instead of one per photo and per box, with every place. A warning: it
 * is how a book is edited away from its originals, and what it says of printing stays. Exports mark and ask about those
 * pages by the render's own findings.
 */
export function awayDiagnostics(notes: readonly AwayNote[]): AuthoringDiagnostic[] {
  return notes.map((note): AuthoringDiagnostic => {
    if (note.away === 'mirror') return mirrorDiagnostic(note);
    const occurrences = note.placed.map(({ spread, cover, page, box, source, where }) => ({ ...(spread ? { spread } : {}), ...(cover ? { cover } : {}), ...(page ? { page } : {}),
      ...(box ? { box } : {}), ...(source ? { source } : {}), ...(where ? { where } : {}) }));
    const placed = new Set(note.placed.map(({ source }) => source)).size;
    return {
      code: occurrences.length ? 'source-unavailable' : 'project-input', stage: 'render', severity: 'warning',
      message: awayText(note) + (occurrences.length ? ' Pages with ' + (placed === 1 ? '1 of these photos' : placed + ' of these photos') + ' are drawn from previews and can only be exported as marked proofs.'
        : ' None of them is in a photo box of the checked pages.'),
      details: { reason: note.away, originals: note.sources.length, placed },
      ...(occurrences.length ? { occurrences } : {}),
      suggestion: suggestions[note.away],
    };
  });
}

const occurrencesOf = (placed: readonly Issue[]) => placed.map(({ spread, cover, page, box, source, where }) => ({ ...(spread ? { spread } : {}), ...(cover ? { cover } : {}), ...(page ? { page } : {}),
  ...(box ? { box } : {}), ...(source ? { source } : {}), ...(where ? { where } : {}) }));
// Texts and files drawn from their copy in the book print as they are shown, so the finding asks for nothing.
function mirrorDiagnostic(note: AwayNote): AuthoringDiagnostic {
  const occurrences = occurrencesOf(note.placed);
  const copies = note.copies ?? { texts: note.sources.length, files: 0 };
  return { code: 'source-mirrored', stage: 'render', severity: 'warning', message: awayText(note),
    details: { reason: note.away, texts: copies.texts, files: copies.files, ...(copies.oldest ? { oldest: copies.oldest } : {}) },
    ...(occurrences.length ? { occurrences } : {}), suggestion: suggestions.mirror };
}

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
