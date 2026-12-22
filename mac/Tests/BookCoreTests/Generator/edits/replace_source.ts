import { History } from './cases';
import type { MakeCases, Originals, Step } from './cases';
import type { Op } from './operations';
import { coverUses, hidden, isSecond, isThorough } from './uses';

// 3030 : 2000 is a hundredth off 3:2 as closely as the numbers can say it, and 3031 : 2000 more than that.
const landscape = { width: 6000, height: 4000 }, smaller = { width: 3000, height: 2000 }, portrait = { width: 4000, height: 6000 }, near = { width: 3030, height: 2000 }, off = { width: 3031, height: 2000 };

export const replace_source: MakeCases = (cases) => {
  const op = 'replace_source', { random } = cases, { project, photoIndex } = cases.open().book, all = isThorough(cases), photos = Object.keys(photoIndex), held = JSON.stringify([project.spreads, project.cover]), used = photos.filter((id) => held.includes('"photo":"' + id + '"')).slice(0, 9), unused = photos.filter((id) => !used.includes(id));
  const replace = (source: unknown, by: unknown): Op => ({ op, source, with: by }), caption = (photo: string, caption: string | null): Op => ({ op: 'set_photo_metadata', photo, values: { caption } });
  const [a, b, c] = used, add = (name: string, originals: Originals | undefined, ...steps: (Op[] | 'undo' | 'redo')[]) => cases.addSteps(name, steps.map((step, n): Step => typeof step === 'string' ? step : { apply: step, random: n * 40, ...(originals ? { originals } : {}) }));
  if (all || isSecond(cases)) for (const operation of [{ op }, { op, source: a }, { op, with: a }, replace(5, a), replace(a, null), replace('a b', a), { ...replace(a, b), extra: 1 }]) cases.add('malformed', [operation]);
  for (const [source, by] of [['none', a], [a, 'none'], ['none', 'nor_this'], [a, 'toString']]) cases.add('refused', [replace(source, by)]);
  cases.add('refused', [replace(a, b), replace(b, 'none')]);
  cases.add('itself', [replace(a, a)]);

  // Of the same shape or not, and with one or both originals unknown.
  for (const [n, id] of (all ? used : used.slice(0, 2)).entries()) {
    const by = used[(n + 1) % used.length];
    if (n % 2) add('same shape', { [id]: landscape, [by]: smaller }, [replace(id, by)], 'undo', 'redo');
    else add('another shape', { [id]: landscape, [by]: portrait }, [replace(id, by)], 'undo', 'redo');
  }
  // With crops in every state: those of photos the samples crop.
  const cropped = used.filter((id) => project.spreads.some((spread) => [spread, spread.pages?.left, spread.pages?.right].some((state) => Object.values(state?.boxes ?? {}).some(({ photo, crops }) => photo === id && crops)))).slice(0, 1);
  for (const id of cropped.length ? cropped : [a]) {
    const by = used.find((other) => other !== id)!;
    for (const originals of [undefined, { [id]: landscape }, { [by]: landscape }, { [id]: smaller, [by]: near }, { [id]: smaller, [by]: off }, { [id]: near, [by]: smaller }].slice(all ? 0 : -2)) add('crops', originals, [replace(id, by)], 'undo');
  }
  for (const id of unused.slice(0, 1)) { add('by an unused one', { [a]: landscape, [id]: smaller }, [replace(a, id)], 'undo', 'redo'); cases.add('of an unused one', [replace(id, a)]); }

  // One photo in more boxes than a message can name, in the book with all cases.
  const known = Object.fromEntries(used.map((id, n) => [id, n % 3 ? landscape : smaller])), chained = all ? used : used.slice(0, 3), chain = chained.slice(1).map((id, n) => replace(chained[n], id));
  add('everywhere', { ...known, [a]: portrait }, [...chain, replace(chained.at(-1), a)], 'undo', 'redo');
  if (all) add('everywhere', known, [...chain, replace(chained.at(-1), a)]);
  add('there and back', { [a]: landscape, [b]: smaller }, [replace(a, b), replace(b, a)], 'undo', 'redo');

  // The caption goes along where the new photo has none: in the book, or by itself.
  const without = [caption(b, null)];
  add('caption', undefined, without, [replace(a, b)], 'undo', 'redo');
  add('caption', { [a]: landscape, [b]: smaller }, [...without, replace(a, b)], 'undo');
  if (all || isSecond(cases)) {
    add('caption', { [b]: { ...landscape, caption: 'Of its own' } }, without, [replace(a, b)], 'undo');
    add('caption', { [b]: { ...landscape, caption: '' } }, without, [replace(a, b)], 'undo');
    add('caption', undefined, [caption(b, '')], [replace(a, b)]);
    add('caption', undefined, [...without, caption(a, '')], [replace(a, b)]);
    add('caption', undefined, [...without, caption(a, null)], [replace(a, b)]);
  }
  // Of a photo in no box: only the caption changes, or nothing.
  add('caption of an unused one', undefined, [replace(a, c)], [replace(a, b)], without, [replace(a, b)], [replace(a, b)], 'undo', 'redo');

  for (const { ops, photo } of coverUses(cases).slice(all ? 0 : -1)) {
    const by = used.find((id) => id !== photo)!;
    if (all) add('on the cover', { [photo!]: landscape, [by]: portrait }, ops, [replace(photo, by)], 'undo', 'redo');
    add('on the cover', { [photo!]: landscape, [by]: smaller }, [...ops, caption(by, null), replace(photo, by)], 'undo');
    if (all) for (const format of Object.keys(cases.book.template.formats)) if (!Object.hasOwn(cases.book.template.coverFormats, format)) cases.add('cover of another format', ops, [{ op: 'select_format', format }, replace(photo, by)], 'undo');
  }
  for (const hide of hidden(cases, all ? 2 : 1)) add('set aside', known, [hide], [replace(a, b), replace(b, c)], 'undo', 'redo');

  // The calendar has no crops, nor anything set aside.
  if (cases.book.name === 'calendar') for (const by of [near, portrait]) {
    const own = new History(cases.open()), crops = { photo: { centerX: .4, centerY: .6, zoom: 1.5 } };
    own.record({}, ({ project: { spreads } }) => { Object.assign(spreads[1].boxes.hero, { crops }); spreads[2].displaced = [{ from: 'spread', box: 'old', state: { params: {}, photo: a, crops, rotation: 90 } }]; });
    own.apply([replace(a, b)], { [a]: smaller, [b]: by }); own.undo(); own.redo();
    cases.addSteps('crops and set aside', own.steps);
  }

  const history = new History(cases.open());
  for (let i = 0; i < (all ? 10 : 5); i++) if (i % 5 === 4) history.undo(); else if (i % 6 === 5) history.redo(); else { const [from, to] = random.some(photos, 2); history.apply([replace(from, to)], { [from]: landscape, [to]: random.pick([smaller, portrait, near]) }); }
  cases.addSteps('history', history.steps);
};
