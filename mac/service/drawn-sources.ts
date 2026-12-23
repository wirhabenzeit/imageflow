// Which sheets a load of the book draws differently. The service loads the book again by itself when a photo's source is
// reached, changed or lost, or its preview came; mostly that changes no picture, or those of a few sheets. The app draws
// again the ones named here (`redraw` of `bookChanged`), so a load that shows what the one before showed draws nothing.
//
// Only what comes from outside the manifests is compared. What an edit changes, whoever made it knows.
import type { OpenProject } from '../../desktop/project';
import { assetUsage } from '../../src/asset-usage';

type Sources = Pick<OpenProject, 'project' | 'photoIndex' | 'photos' | 'texts' | 'sources' | 'templateHash'>;
/** `look`: what the sheets that hold the photo draw of it. `facts`: what every sheet may read of it (`ctx.book.spreads`),
 *  which is nothing while the photo has no picture (`spreadIndex` in src/template.tsx). */
type Photo = { look: string; facts?: string };

function photoOf(book: Sources, id: string): Photo {
  const photo = book.photos.get(id);
  // A photo without a picture is a placeholder that says whether one is coming.
  if (!photo) return { look: book.sources?.['photo:' + id]?.pending ? 'pending' : 'missing' };
  const { key, width, height, captured, location, camera, provided } = photo;
  const facts = JSON.stringify([width, height, captured, location, camera, provided]);
  return { look: key + facts, facts };
}

/** What any sheet may draw from: a text runs on through boxes, its header is in the book's index, and a file can be read by name. */
function sharedOf(book: Sources) {
  return new Map([...Object.entries(book.texts), ...Object.entries(book.sources ?? {}).filter(([, { kind }]) => kind !== 'photo')
    .map(([key, { state, digest, problem, mirrored }]) => [key, JSON.stringify([state, digest, problem, mirrored])] as const)]);
}
const templateOf = (book: Sources, network: readonly string[]) => JSON.stringify([book.templateHash, [...network].sort()]);

/** The sources as the app was last told of them. */
export class DrawnSources {
  private template: string;
  private shared: Map<string, string>;
  private photos: Map<string, Photo>;

  constructor(book: Sources, network: readonly string[]) {
    this.template = templateOf(book, network);
    this.shared = sharedOf(book);
    this.photos = new Map(Object.keys(book.photoIndex).map((id) => [id, photoOf(book, id)]));
  }

  /** The book has other sources: a new one is drawn by the edit that brought it, as it is now. */
  edited(book: Sources) {
    for (const [key, value] of sharedOf(book)) if (!this.shared.has(key)) this.shared.set(key, value);
    for (const id of Object.keys(book.photoIndex)) if (!this.photos.has(id)) this.photos.set(id, photoOf(book, id));
  }

  /** The sheets that `book`, which the app is told of now, draws differently; undefined for all of them. */
  changed(book: Sources, network: readonly string[]): string[] | undefined {
    const before = { template: this.template, shared: this.shared, photos: this.photos };
    this.template = templateOf(book, network);
    this.shared = sharedOf(book);
    this.photos = new Map();
    const used = assetUsage(book, book.project.spreads.map(() => '')).photo;
    // Previews come in several loads. What other sheets may read of the photos is due once, with the last of them.
    const coming = Object.keys(used).some((id) => book.sources?.['photo:' + id]?.pending);
    const redraw = new Set<string>();
    let all = this.template !== before.template || [...this.shared].some(([key, value]) => before.shared.get(key) !== value);
    for (const id of Object.keys(book.photoIndex)) {
      const now = photoOf(book, id), then = before.photos.get(id);
      const places = Object.hasOwn(used, id) ? used[id] : [];
      if (now.look !== then?.look) for (const { spread } of places) redraw.add(spread);
      const other = places.length > 0 && now.facts !== then?.facts;
      if (other && !coming) all = true;
      this.photos.set(id, { look: now.look, facts: other && coming ? then?.facts : now.facts });
    }
    // A setting of the whole book names one.
    return all || redraw.has('') ? undefined : [...redraw];
  }
}
