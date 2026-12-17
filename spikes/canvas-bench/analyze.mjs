// Metrics of one benchmark run from what the window showed (the recorder's frames) and what the app reported (its
// per-frame samples). See README.md for what each one means.
//
//   node spikes/canvas-bench/analyze.mjs <dir>/<app>/<run-id>   re-analyses a run that bench.mjs saved
//   node spikes/canvas-bench/analyze.mjs <dir>                  re-analyses all of them and rewrites results.md
import { readdirSync, readFileSync, statSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HITCH_MS = 25; // one and a half frames at 60 Hz

export function analyze(base, run) {
  run ??= JSON.parse(readFileSync(base + '.run.json', 'utf8'));
  const meta = JSON.parse(readFileSync(base + '.json', 'utf8'));
  const pixels = readFileSync(base + '.gray');
  const { width: W, height: H } = meta;
  const size = W * H;
  const changedShare = (k) => {
    if (k === 0) return 1;
    let changed = 0, n = 0;
    for (let i = 0; i < size; i += 16, n++) if (Math.abs(pixels[k * size + i] - pixels[(k - 1) * size + i]) > 8) changed++;
    return changed / n;
  };
  // ScreenCaptureKit also delivers frames whose luma did not change (a chroma or sub-pixel update). Only frames that
  // visibly differ from the one before count: at least 20 of a 1-in-16 sample of pixels changed by more than 8 levels.
  const frames = meta.frames.map((f, k) => ({ t: f.t, k })).filter(({ k }) => {
    if (k === 0) return true;
    let changed = 0;
    for (let i = 0; i < size; i += 16) if (Math.abs(pixels[k * size + i] - pixels[(k - 1) * size + i]) > 8 && ++changed >= 20) return true;
    return false;
  });
  // The capture is the whole window at the window server's size for it, which need not be AppKit's (the lock screen
  // shows windows smaller, for one); the drivers give the content rectangle in AppKit points, at the window's bottom.
  const [cx, cy, cw, ch] = run.geometry.window;
  const k = W / cw;
  const toPixel = (p) => ({ x: (p.x - cx) * k, y: H - (cy + ch - p.y) * k });
  const at = (k, x, y) => {
    const xi = Math.round(x), yi = Math.round(y);
    return xi < 0 || yi < 0 || xi >= W || yi >= H ? -1 : pixels[k * size + yi * W + xi];
  };

  const events = new Map(run.events.map((e) => [e.i, e.t]));
  const tick = 16_666_667;
  // Runs of consecutive ticks with input; the pauses between them are not hitches.
  const segments = [];
  run.ticks.forEach((t, i) => {
    if (t.t === 'idle' || !events.has(i)) return;
    const last = segments.at(-1);
    if (last && last.to === i - 1) last.to = i; else segments.push({ from: i, to: i });
  });
  if (!frames.length) return { frames: 0, error: 'no frames captured (is the screen locked or the display asleep?)' };
  const inputStart = events.get(segments[0].from);
  const inputEnd = events.get(segments.at(-1).to) + tick;

  // Frame pacing while input runs: every tick should show a new frame.
  const gaps = [];
  let shown = 0, expected = 0;
  for (const { from, to } of segments) {
    const start = events.get(from), end = events.get(to) + tick;
    expected += to - from + 1;
    const inside = frames.filter((f) => f.t > start && f.t <= end).map((f) => f.t);
    shown += inside.length;
    const edges = [start, ...inside, end];
    for (let i = 1; i < edges.length; i++) gaps.push((edges[i] - edges[i - 1]) / 1e6);
  }
  const sorted = [...gaps].sort((a, b) => a - b);
  const first = frames.find((f) => f.t > inputStart);
  // After the input, only changes over 0.2 % of the window count: overlay scroll bars fade out for about 0.7 s.
  const after = frames.filter((f) => f.t > inputEnd && changedShare(f.k) > 0.002);
  const metrics = {
    frames: shown, ticks: expected,
    hitches: gaps.filter((g) => g > HITCH_MS).length,
    worstGapMs: round(sorted.at(-1)),
    p95GapMs: round(sorted[Math.floor(sorted.length * 0.95)]),
    firstFrameMs: first ? round((first.t - inputStart) / 1e6) : null,
    // How long the picture kept changing after the last input: layout that waited for the gesture to end.
    settleMs: after.length ? round((after.at(-1).t - inputEnd) / 1e6) : 0,
  };

  const samples = (run.samples ?? []).filter((s) => s.t >= inputStart - tick && s.t <= (after.at(-1)?.t ?? inputEnd) + 200e6);
  if (run.scenario.startsWith('scroll')) {
    // Visible cached sheets that showed no artwork, as each app reported per frame.
    let blankMs = 0;
    for (let i = 1; i < samples.length; i++) if (samples[i - 1].blank > 0) blankMs += (samples[i].t - samples[i - 1].t) / 1e6;
    metrics.blankSamples = samples.filter((s) => s.blank > 0).length;
    metrics.blankMs = round(blankMs);
  }
  if (run.scenario.startsWith('resize') && samples.length) {
    // Where the document point that was at the viewport's centre is, relative to that centre.
    const [x0, y0] = samples[0].anchor;
    metrics.readingDriftPt = round(Math.max(...samples.map((s) => Math.hypot(s.anchor[0] - x0, s.anchor[1] - y0))));
  }
  if (run.scenario.startsWith('pinch')) Object.assign(metrics, track());
  return metrics;

  // Follows the photo under the pinch anchor P, and a point on the live sheet Q, through the frames. A pinch anchored
  // at P shows a point T at P + s (T - P) at zoom s: the offset from there is drift. Scale and offset are searched
  // together against the last frame before the pinch.
  function track() {
    const ref = [...frames].reverse().find((f) => f.t <= inputStart) ?? frames[0];
    const P = toPixel(run.P), Q = toPixel(run.Q);
    const R = Math.round(32 * k), STEP = 2;
    const offsets = [];
    for (let dy = -R; dy <= R; dy += STEP) for (let dx = -R; dx <= R; dx += STEP) offsets.push(dx, dy);
    // The sheets the two points are on, in pixels: a patch that straddled a sheet's edge would mix two motions.
    const sheetOf = (point) => {
      const rect = run.geometry.sheets?.find(([x, y, w, h]) => point.x >= x && point.x <= x + w && point.y >= y && point.y <= y + h);
      if (!rect) return null;
      const a = toPixel({ x: rect[0], y: rect[1] }), b = toPixel({ x: rect[0] + rect[2], y: rect[1] + rect[3] });
      return { left: a.x + R, top: a.y + R, right: b.x - R, bottom: b.y - R };
    };
    // The most textured patch near a point, inside its sheet: blank paper would match anywhere.
    const textured = (c, inside) => {
      let best = null;
      for (let oy = -64; oy <= 64; oy += 8) for (let ox = -64; ox <= 64; ox += 8) {
        const x = c.x + ox, y = c.y + oy;
        if (inside && (x < inside.left || x > inside.right || y < inside.top || y > inside.bottom)) continue;
        let sum = 0, sq = 0, n = 0;
        for (let i = 0; i < offsets.length; i += 2) {
          const v = at(ref.k, c.x + ox + offsets[i], c.y + oy + offsets[i + 1]);
          if (v < 0) { n = 0; break; }
          sum += v; sq += v * v; n++;
        }
        if (!n) continue;
        const sd = Math.sqrt(sq / n - (sum / n) ** 2);
        if (!best || sd > best.sd) best = { x: c.x + ox, y: c.y + oy, sd };
      }
      return best && best.sd > 12 ? best : null;
    };
    const tp = textured(P, sheetOf(run.P)), tq = textured(Q, sheetOf(run.Q));
    if (!tp) return { drift: 'untrackable' };
    const refValues = (t) => { const v = []; for (let i = 0; i < offsets.length; i += 2) v.push(at(ref.k, t.x + offsets[i], t.y + offsets[i + 1])); return v; };
    const rp = refValues(tp), rq = tq && refValues(tq);
    // Mean absolute difference of the patch around T, shown at zoom s with offset o.
    const cost = (k, t, r, s, ox, oy) => {
      let sum = 0, n = 0;
      const bx = P.x + s * (t.x - P.x) + ox, by = P.y + s * (t.y - P.y) + oy;
      for (let i = 0, j = 0; i < offsets.length; i += 2, j++) {
        const v = at(k, bx + s * offsets[i], by + s * offsets[i + 1]);
        if (v < 0) return Infinity;
        sum += Math.abs(v - r[j]); n++;
      }
      return sum / n;
    };
    const search = (k, t, r, scales, range, step, center = [0, 0]) => {
      let best = { c: Infinity };
      for (const s of scales) for (let oy = center[1] - range; oy <= center[1] + range; oy += step) for (let ox = center[0] - range; ox <= center[0] + range; ox += step) {
        const c = cost(k, t, r, s, ox, oy);
        if (c < best.c) best = { c, s, ox, oy };
      }
      return best;
    };
    const around = (s, span, step) => { const out = []; for (let x = s * (1 - span); x <= s * (1 + span) + 1e-9; x *= 1 + step) out.push(x); return out; };
    const wide = []; for (let s = 0.25; s <= 4; s *= 1.02) wide.push(s);
    let s = 1, lost = 0, liveLost = 0, maxP = 0, maxQ = 0, maxStep = 0, peak = 1, prev = null, endP = 0, endQ = null, qFrames = 0;
    for (const f of frames.filter((f) => f.t > inputStart)) {
      let best = search(f.k, tp, rp, around(s, 0.06, 0.01), 20, 2);
      if (best.c > 30) best = search(f.k, tp, rp, wide, 20, 4);
      if (best.c > 30) { lost++; continue; }
      best = search(f.k, tp, rp, around(best.s, 0.01, 0.002), 2, 1, [best.ox, best.oy]);
      s = best.s;
      peak = Math.max(peak, s);
      const drift = Math.hypot(best.ox, best.oy);
      maxP = Math.max(maxP, drift);
      if (prev) maxStep = Math.max(maxStep, Math.hypot(best.ox - prev[0], best.oy - prev[1]));
      prev = [best.ox, best.oy];
      endP = drift;
      if (rq) {
        // The live sheet at the same zoom: it should move with everything else.
        const q = search(f.k, tq, rq, [s], 40, 2, [best.ox, best.oy]);
        if (q.c > 30) liveLost++;
        else {
          const refined = search(f.k, tq, rq, [s], 2, 1, [q.ox, q.oy]);
          const d = Math.hypot(refined.ox - best.ox, refined.oy - best.oy);
          if (process.env.TRACK_DEBUG) console.error(`${round((f.t - inputStart) / 1e6)} ms  zoom ${round(s, 3)}  pointer ${best.ox},${best.oy}  live ${refined.ox - best.ox},${refined.oy - best.oy}`);
          maxQ = Math.max(maxQ, d);
          endQ = d;
          qFrames++;
        }
      }
    }
    // Searches run in capture pixels; drift is reported in points.
    return { zoomPeak: round(peak, 2), zoomEnd: round(s, 2), driftPt: round(maxP / k), driftEndPt: round(endP / k), driftStepPt: round(maxStep / k),
      liveDriftPt: rq ? round(maxQ / k) : 'untrackable', liveEndPt: endQ === null ? null : round(endQ / k), liveFrames: qFrames, liveLostFrames: liveLost, lostFrames: lost };
  }
}

/** Medians over the repetitions, one row per scenario and app. */
export function markdown(rows) {
  const columns = [
    ['frames', 'Frames / ticks', (r) => `${r.frames} / ${r.ticks}`],
    ['hitches', 'Hitches', (r) => r.hitches],
    ['worstGapMs', 'Worst gap ms', (r) => r.worstGapMs],
    ['firstFrameMs', 'First frame ms', (r) => r.firstFrameMs],
    ['settleMs', 'Settle ms', (r) => r.settleMs],
    ['driftPt', 'Pointer drift pt', (r) => r.driftPt],
    ['liveDriftPt', 'Live-sheet drift pt', (r) => r.liveDriftPt],
    ['blankMs', 'Blank ms', (r) => r.blankMs],
    ['readingDriftPt', 'Reading drift pt', (r) => r.readingDriftPt],
  ];
  const median = (values) => { const v = values.filter((x) => typeof x === 'number').sort((a, b) => a - b); return v.length ? v[Math.floor(v.length / 2)] : values[0]; };
  const groups = new Map();
  for (const row of rows) {
    const key = row.scenario + '\u0000' + row.app;
    groups.set(key, [...(groups.get(key) ?? []), row]);
  }
  const used = columns.filter(([key]) => rows.some((r) => r[key] !== undefined));
  const lines = ['| Scenario | App | ' + used.map((c) => c[1]).join(' | ') + ' |', '|---|---|' + used.map(() => '---:').join('|') + '|'];
  for (const [key, group] of groups) {
    const [scenario, app] = key.split('\u0000');
    const merged = Object.fromEntries(Object.keys(group[0]).map((k) => [k, median(group.map((g) => g[k]))]));
    lines.push(`| ${scenario} | ${app} | ` + used.map(([k, , show]) => merged[k] === undefined ? '' : show(merged)).join(' | ') + ' |');
  }
  return lines.join('\n') + '\n';
}

function round(value, digits = 1) {
  return value === undefined || value === null ? value : Math.round(value * 10 ** digits) / 10 ** digits;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const target = process.argv[2];
  if (!statSync(target, { throwIfNoEntry: false })?.isDirectory()) console.log(JSON.stringify(analyze(target)));
  else {
    // A whole benchmark result: analyse every run again and rewrite metrics.jsonl and results.md.
    const rows = [];
    for (const app of readdirSync(target).filter((name) => statSync(join(target, name)).isDirectory())) {
      for (const file of readdirSync(join(target, app)).filter((name) => name.endsWith('.run.json')).sort()) {
        const base = join(target, app, file.slice(0, -'.run.json'.length));
        const run = JSON.parse(readFileSync(base + '.run.json', 'utf8'));
        rows.push({ app, scenario: run.scenario, rep: run.rep, ...analyze(base, run) });
      }
    }
    writeFileSync(join(target, 'metrics.jsonl'), rows.map((row) => JSON.stringify(row)).join('\n') + '\n');
    const table = markdown(rows);
    writeFileSync(join(target, 'results.md'), table);
    console.log(table);
  }
}
