// New spreads, with contents their layouts take, for the cases of the commands that make some.
import type { ProjectFiles } from '../../../../../src/project';
import type { Json, Random } from '../shared';
import { validValues } from './values';

/** Something for every parameter, box and element of a layout, or for some of them. */
export function initialContent(random: Random, layout: Json, { project, photoIndex }: ProjectFiles, share = 1): Json {
  const takes = () => random.next() < share, photos = Object.keys(photoIndex), texts = Object.keys(project.texts);
  const params = (declared: Json) => Object.fromEntries(Object.entries<Json>(declared).filter(takes).map(([key, param]) => [key, validValues(random, param, undefined, project)[0]]).filter(([, value]) => value !== undefined));
  const box = ({ type, parameters }: Json) => {
    if (type === 'markdown') return { ...(texts.length && takes() ? { text: random.pick(texts) } : {}), params: params(parameters) };
    if (!photos.length || !takes()) return { params: params(parameters) };
    const place = () => ({ centerX: random.int(101) / 100, centerY: random.next(), zoom: 1 + random.int(190) / 10 });
    return { photo: random.pick(photos), params: params(parameters), ...(takes() ? { crops: { [layout.id]: place() } } : {}), ...(takes() ? { focus: { centerX: random.next(), centerY: .5 } } : {}) };
  };
  return { params: params(layout.parameters), boxes: Object.fromEntries(Object.entries<Json>(layout.boxes).filter(([, { type }]) => type !== 'photoSet').filter(takes).map(([id, declared]) => [id, box(declared)])),
    elements: Object.fromEntries(Object.entries<Json>(layout.elements).filter(takes).map(([id, element]) => [id, { params: params(element.parameters) }])) };
}
/** The layouts of a template with their IDs, those for whole spreads and those for single pages. */
export function layoutsOf(template: Json): { all: Json[]; spreads: Json[]; pages: Json[]; fitting: Json[] } {
  const all = Object.entries<Json>(template.spreads).map(([id, layout]) => ({ ...layout, id })), spreads = all.filter(({ span }) => span !== 'page'), pages = all.filter(({ span }) => span === 'page');
  return { all, spreads, pages, fitting: template.format.structure.facingPages === false ? pages : spreads };
}
