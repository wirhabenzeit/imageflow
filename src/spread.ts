export type Crop = { x: number; y: number; width: number; height: number };
export type Placement = { centerX: number; centerY: number; zoom: number };
export type Dimensions = { width: number; height: number };

export const centered: Placement = { centerX: 0.5, centerY: 0.5, zoom: 1 };

export function getCrop(photo: Dimensions, placement: Placement, frameAspect: number): Crop {
  const aspect = frameAspect / (photo.width / photo.height);
  const width = Math.min(1, aspect) / placement.zoom;
  const height = Math.min(1, 1 / aspect) / placement.zoom;

  return {
    x: Math.max(0, Math.min(1 - width, placement.centerX - width / 2)),
    y: Math.max(0, Math.min(1 - height, placement.centerY - height / 2)),
    width,
    height,
  };
}

// The placement that shows `crop`, with its centre clamped the way getCrop clamps it. Values are rounded so
// project.json stays readable.
export function placementOf(crop: Crop, zoom: number): Placement {
  const round = (value: number) => Math.round(value * 10000) / 10000;
  return { centerX: round(crop.x + crop.width / 2), centerY: round(crop.y + crop.height / 2), zoom: round(zoom) };
}
export const maxZoom = 20;

type Cropped = { crops?: Record<string, Placement>; focus?: { centerX: number; centerY: number } };

// How a box shows its photo: mirrored left to right first (`mirror`), then turned clockwise by `rotation` degrees.
// The eight combinations are every way to turn and flip a picture, so flipping top to bottom needs no field of its
// own. A box stores only what differs from the photo as imported. Crops and the focus are in the turned photo's
// coordinates, so everything that reads a crop works on the turned photo as it would on any other.
export type Orientation = { rotation: 0 | 90 | 180 | 270; mirror: boolean };
export type Oriented = { rotation?: number; mirror?: boolean };
export type Turn = 'left' | 'right' | 'flip-horizontal' | 'flip-vertical';
export const upright: Orientation = { rotation: 0, mirror: false };
const quarter = (degrees: number) => ((Math.round(degrees / 90) % 4 + 4) % 4 * 90) as Orientation['rotation'];
export function orientationOf(box: Oriented | undefined): Orientation {
  return { rotation: quarter(Number(box?.rotation) || 0), mirror: box?.mirror === true };
}
export const isUpright = (box: Oriented | undefined) => { const { rotation, mirror } = orientationOf(box); return !rotation && !mirror; };
/** The photo's size as the box shows it: a quarter turn swaps width and height. */
export function orientedSize<T extends Dimensions>(photo: T, box: Oriented | undefined): T {
  return orientationOf(box).rotation % 180 ? { ...photo, width: photo.height, height: photo.width } : photo;
}
// The address of a photo's turned rendition: a segment before the photo's own (`…/turned/90m/photo/<id>`), so what
// follows the ID (a rendition width) and what reads the end of the address stay as they are.
export const orientationKey = ({ rotation, mirror }: Orientation) => rotation + (mirror ? 'm' : '');
export function orientedSource(src: string, box: Oriented | undefined) {
  const orientation = orientationOf(box);
  return isUpright(orientation) ? src : src.replace(/\/(photo|proof-photo|thumb)\/([\w-]+(?:\/\d+)?)$/, '/turned/' + orientationKey(orientation) + '/$1/$2');
}
export function parseOrientation(key: string): Orientation | undefined {
  const match = /^(0|90|180|270)(m?)$/.exec(key);
  return match ? { rotation: Number(match[1]) as Orientation['rotation'], mirror: !!match[2] } : undefined;
}

// Turns or flips the photo as the box shows it now. The focus and each layout's crop keep the same part of the
// picture in view: their centres move with it. A flip or half turn keeps a crop exactly; after a quarter turn the
// frame cuts the other way, so the crop keeps its centre and zoom.
export function turn(box: Cropped & Oriented, by: Turn) {
  const { rotation, mirror } = orientationOf(box);
  const next: Orientation = by === 'right' ? { rotation: quarter(rotation + 90), mirror } : by === 'left' ? { rotation: quarter(rotation - 90), mirror }
    : { rotation: quarter((by === 'flip-vertical' ? 180 : 0) - rotation), mirror: !mirror };
  const round = (value: number) => Math.round(value * 10000) / 10000;
  const moved = <P extends { centerX: number; centerY: number }>(point: P): P => {
    const { centerX: x, centerY: y } = point;
    const [centerX, centerY] = by === 'right' ? [1 - y, x] : by === 'left' ? [y, 1 - x] : by === 'flip-horizontal' ? [1 - x, y] : [x, 1 - y];
    return { ...point, centerX: round(centerX), centerY: round(centerY) };
  };
  if (box.focus) box.focus = moved(box.focus);
  if (box.crops) box.crops = Object.fromEntries(Object.entries(box.crops).map(([layout, crop]) => [layout, moved(crop)]));
  if (next.rotation) box.rotation = next.rotation; else delete box.rotation;
  if (next.mirror) box.mirror = true; else delete box.mirror;
}
export const turnNotice: Record<Turn, string> = { left: 'Photo rotated left', right: 'Photo rotated right',
  'flip-horizontal': 'Photo flipped horizontally', 'flip-vertical': 'Photo flipped vertically' };
// Sets how a box shows its photo outright, as `set_crop` does, by the turns that lead there: the focus and the crops
// of every layout follow the picture, as they do for a turn made in the app.
export function reorient(box: Cropped & Oriented, orientation: Orientation) {
  if (orientationOf(box).mirror !== orientation.mirror) turn(box, 'flip-horizontal');
  while (orientationOf(box).rotation !== orientation.rotation) turn(box, 'right');
}

// The crop a photo box shows in a layout: the layout's own, else a fill around the focus, else a centred fill.
export function placementIn(box: Cropped | undefined, layout: string): Placement {
  const own = box?.crops && Object.hasOwn(box.crops, layout) ? box.crops[layout] : undefined;
  return own ?? (box?.focus ? { ...box.focus, zoom: 1 } : centered);
}

// Sets a layout's crop; its centre becomes the focus other layouts without a crop fill around. A centred fill
// stores nothing: the layout falls back to it, and so do the others.
export function setPlacement(box: Cropped, layout: string, placement: Placement) {
  const { centerX, centerY, zoom } = placement;
  const crops = { ...box.crops };
  delete crops[layout];
  if (centerX === .5 && centerY === .5 && zoom === 1) delete box.focus;
  else {
    crops[layout] = placement;
    box.focus = { centerX, centerY };
  }
  if (Object.keys(crops).length) box.crops = crops;
  else delete box.crops;
}
