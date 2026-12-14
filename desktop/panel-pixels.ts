import type { BrowserWindow } from 'electron';
import sharp from 'sharp';
import { sentinelMatches, sentinelSamples, sentinelStrip } from '../src/capture-sentinel';
import type { Rgb, Sentinel } from '../src/capture-sentinel';

// Read the compositor once. Encoding the full Retina surface as PNG and decoding it for each
// marker sample was more work than encoding the actual tiles. The capture window is opaque.
export async function panelPixels(window: BrowserWindow, sentinel: Sentinel, width: number, height: number) {
  const area = { x: 0, y: 0, width, height: height + sentinelStrip.height };
  const image = await window.webContents.capturePage(area, { stayHidden: true });
  if (image.isEmpty()) return;
  const bitmap = image.toBitmap();
  const scale = Math.sqrt(bitmap.length / (area.width * area.height * 4));
  const w = Math.round(area.width * scale), h = Math.round(area.height * scale);
  if (w * h * 4 !== bitmap.length || w < width || h < area.height) return;
  // Electron's native bitmap on macOS is BGRA. Verify its channels against the painted marker.
  const samples = sentinelSamples(height).map(({ x, y }): Rgb => {
    const offset = 4 * (Math.floor(y * scale) * w + Math.floor(x * scale));
    return [bitmap[offset + 2], bitmap[offset + 1], bitmap[offset]];
  });
  if (!sentinelMatches(samples, sentinel)) return;
  return sharp(bitmap, { raw: { width: w, height: h, channels: 4 } })
    .extract({ left: 0, top: 0, width: w, height: Math.round(height * scale) })
    .resize(width, height, { fit: 'fill' }).recomb([[0, 0, 1], [0, 1, 0], [1, 0, 0]])
    .raw().toBuffer();
}
