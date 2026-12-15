import type { BrowserWindow } from 'electron';
import sharp from './sharp-runtime';
import { sentinelMatches, sentinelSamples, sentinelStrip } from '../src/capture-sentinel';
import type { Rgb, Sentinel } from '../src/capture-sentinel';

export type CropSpec = { id: string; crop: { left: number; top: number; width: number; height: number } };
export type EncodedCrop = { id: string; bytes: Uint8Array; mimeType: 'image/webp' };

// Extract one BGRA rectangle from Electron's compositor bitmap into a tight RGBA buffer (swapping R and B).
// Cropping directly out of the raw surface skips empty margins/gaps and avoids a full-frame sharp recomb pass.
function bgraCropToRgba(bitmap: Buffer, strideW: number, left: number, top: number, cw: number, ch: number) {
  const rgba = Buffer.allocUnsafe(cw * ch * 4);
  let dst = 0;
  for (let row = 0; row < ch; row++) {
    let src = ((top + row) * strideW + left) * 4;
    const end = src + cw * 4;
    while (src < end) {
      rgba[dst] = bitmap[src + 2];
      rgba[dst + 1] = bitmap[src + 1];
      rgba[dst + 2] = bitmap[src];
      rgba[dst + 3] = 255;
      src += 4;
      dst += 4;
    }
  }
  return rgba;
}

// Read the compositor once, verify the painted sentinel directly on its BGRA bitmap, and encode each sheet crop in
// parallel as WebP while preserving Retina sharpness up to `maxCropWidth`.
export async function capturePanelCrops(
  window: BrowserWindow, sentinel: Sentinel, width: number, height: number,
  crops: readonly CropSpec[], maxCropWidth: number, signal?: AbortSignal,
): Promise<EncodedCrop[] | undefined> {
  const area = { x: 0, y: 0, width, height: height + sentinelStrip.height };
  const image = await window.webContents.capturePage(area, { stayHidden: true });
  if (image.isEmpty()) return;
  const bitmap = image.toBitmap();
  const scale = Math.sqrt(bitmap.length / (area.width * area.height * 4));
  const w = Math.round(area.width * scale), h = Math.round(area.height * scale);
  if (w * h * 4 !== bitmap.length || w < width || h < area.height) return;
  // Electron's native bitmap is BGRA on little-endian platforms. Verify its channels against the painted marker.
  const samples = sentinelSamples(height).map(({ x, y }): Rgb => {
    const offset = 4 * (Math.floor(y * scale) * w + Math.floor(x * scale));
    return [bitmap[offset + 2], bitmap[offset + 1], bitmap[offset]];
  });
  if (!sentinelMatches(samples, sentinel)) return;
  signal?.throwIfAborted();
  return Promise.all(crops.map(async ({ id, crop }): Promise<EncodedCrop> => {
    const left = Math.max(0, Math.min(w - 1, Math.round(crop.left * scale)));
    const top = Math.max(0, Math.min(h - 1, Math.round(crop.top * scale)));
    const right = Math.max(left + 1, Math.min(w, Math.round((crop.left + crop.width) * scale)));
    const bottom = Math.max(top + 1, Math.min(h, Math.round((crop.top + crop.height) * scale)));
    const cw = right - left, ch = bottom - top;
    const rgba = bgraCropToRgba(bitmap, w, left, top, cw, ch);
    let pipeline = sharp(rgba, { raw: { width: cw, height: ch, channels: 4 } });
    if (cw > maxCropWidth) {
      pipeline = pipeline.resize({ width: maxCropWidth, withoutEnlargement: true });
    }
    const bytes = await pipeline.webp({ quality: 86, effort: 2 }).toBuffer();
    return { id, bytes: new Uint8Array(bytes.buffer, bytes.byteOffset, bytes.byteLength), mimeType: 'image/webp' };
  }));
}
