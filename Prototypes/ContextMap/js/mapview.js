// The map: chunks drawn on a canvas, with pan and zoom, hover and selection,
// and emphasis for whatever a finding, a region or a chunk is about.
//
// Colour carries one thing at a time (what a chunk is, how near it is to the
// focus, or how old it is); shape always says what kind it is; fill says what
// the selected request did with it: solid when sent, pale with an outline when
// masked, an outline alone when folded into a summary.

import { KINDS, SENT, MASKED, FOLDED, ABSENT } from './chunk.js';

const TAU = Math.PI * 2;
const FAMILY_COLOUR = { scaffold: 's1', dialogue: 's2', traffic: 's3' };
const reducedMotion = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
const clamp = (x, lo, hi) => Math.min(hi, Math.max(lo, x));

/** Legend glyphs for each shape, as SVG path data in a 14 x 14 box. */
export const GLYPHS = {
  circle: '<circle cx="7" cy="7" r="5"/>',
  square: '<rect x="2.5" y="2.5" width="9" height="9"/>',
  diamond: '<path d="M7 1 13 7 7 13 1 7z"/>',
  triangle: '<path d="M7 1.5 12.8 11.5H1.2z"/>',
  triangleDown: '<path d="M7 12.5 12.8 2.5H1.2z"/>',
  triangleRight: '<path d="M12.5 7 2.5 12.8V1.2z"/>',
  star: `<path d="${starPath(7, 7, 6.4)}"/>`,
};

function starPath(x, y, s) {
  let d = '';
  for (let i = 0; i < 10; i++) {
    const a = -Math.PI / 2 + (i * Math.PI) / 5;
    const r = i % 2 ? s * 0.45 : s;
    d += `${i ? 'L' : 'M'}${(x + Math.cos(a) * r).toFixed(2)} ${(y + Math.sin(a) * r).toFixed(2)}`;
  }
  return d + 'z';
}

function trace(ctx, shape, x, y, r) {
  ctx.beginPath();
  const s = r * 1.25;
  switch (shape) {
    case 'square':
      ctx.rect(x - r * 0.9, y - r * 0.9, r * 1.8, r * 1.8);
      break;
    case 'diamond':
      ctx.moveTo(x, y - s);
      ctx.lineTo(x + s, y);
      ctx.lineTo(x, y + s);
      ctx.lineTo(x - s, y);
      ctx.closePath();
      break;
    case 'triangle':
      ctx.moveTo(x, y - s);
      ctx.lineTo(x + s * 0.95, y + s * 0.7);
      ctx.lineTo(x - s * 0.95, y + s * 0.7);
      ctx.closePath();
      break;
    case 'triangleDown':
      ctx.moveTo(x, y + s);
      ctx.lineTo(x + s * 0.95, y - s * 0.7);
      ctx.lineTo(x - s * 0.95, y - s * 0.7);
      ctx.closePath();
      break;
    case 'triangleRight':
      ctx.moveTo(x + s, y);
      ctx.lineTo(x - s * 0.7, y + s * 0.95);
      ctx.lineTo(x - s * 0.7, y - s * 0.95);
      ctx.closePath();
      break;
    case 'star':
      for (let i = 0; i < 10; i++) {
        const a = -Math.PI / 2 + (i * Math.PI) / 5;
        const d = i % 2 ? r * 0.62 : r * 1.4;
        ctx[i ? 'lineTo' : 'moveTo'](x + Math.cos(a) * d, y + Math.sin(a) * d);
      }
      ctx.closePath();
      break;
    default:
      ctx.arc(x, y, r, 0, TAU);
  }
}

/** The page's colours as the current theme resolves them. */
function themeColours() {
  const probe = document.createElement('i');
  probe.style.display = 'none';
  document.body.append(probe);
  const colours = {};
  for (const name of ['map', 'ink', 'ink2', 'muted', 's1', 's2', 's3', 'rel0', 'rel1', 'line']) {
    probe.style.color = `var(--${name})`;
    colours[name] = (getComputedStyle(probe).color.match(/[\d.]+/g) ?? ['0', '0', '0']).slice(0, 3).map(Number);
  }
  probe.remove();
  return colours;
}

const rgba = (c, a = 1) => `rgba(${c[0] | 0},${c[1] | 0},${c[2] | 0},${a})`;
const mix = (a, b, t) => a.map((x, i) => x + (b[i] - x) * t);

/** Centres points and turns them so their longest spread runs along x. */
function orient(points) {
  const n = points.length / 2;
  let mx = 0;
  let my = 0;
  for (let i = 0; i < n; i++) {
    mx += points[2 * i] / n;
    my += points[2 * i + 1] / n;
  }
  let sxx = 0;
  let syy = 0;
  let sxy = 0;
  for (let i = 0; i < n; i++) {
    const x = points[2 * i] - mx;
    const y = points[2 * i + 1] - my;
    sxx += x * x;
    syy += y * y;
    sxy += x * y;
  }
  const t = 0.5 * Math.atan2(2 * sxy, sxx - syy);
  const cos = Math.cos(t);
  const sin = Math.sin(t);
  const out = new Float32Array(points.length);
  for (let i = 0; i < n; i++) {
    const x = points[2 * i] - mx;
    const y = points[2 * i + 1] - my;
    out[2 * i] = x * cos + y * sin;
    out[2 * i + 1] = -x * sin + y * cos;
  }
  return out;
}

/** Turns (and if it fits better, mirrors) `next` onto `prev`, so a redrawn map keeps its bearings. */
function align(next, prev) {
  const n = next.length / 2;
  let best = null;
  for (const mirror of [1, -1]) {
    let a = 0;
    let b = 0;
    for (let i = 0; i < n; i++) {
      const x = next[2 * i];
      const y = next[2 * i + 1] * mirror;
      a += x * prev[2 * i] + y * prev[2 * i + 1];
      b += x * prev[2 * i + 1] - y * prev[2 * i];
    }
    const t = Math.atan2(b, a);
    const fit = Math.hypot(a, b);
    if (!best || fit > best.fit) best = { mirror, t, fit };
  }
  const cos = Math.cos(best.t);
  const sin = Math.sin(best.t);
  const out = new Float32Array(next.length);
  for (let i = 0; i < n; i++) {
    const x = next[2 * i];
    const y = next[2 * i + 1] * best.mirror;
    out[2 * i] = x * cos - y * sin;
    out[2 * i + 1] = x * sin + y * cos;
  }
  return out;
}

function boundsOf(pos) {
  let x0 = Infinity;
  let y0 = Infinity;
  let x1 = -Infinity;
  let y1 = -Infinity;
  for (let i = 0; i < pos.length; i += 2) {
    x0 = Math.min(x0, pos[i]);
    x1 = Math.max(x1, pos[i]);
    y0 = Math.min(y0, pos[i + 1]);
    y1 = Math.max(y1, pos[i + 1]);
  }
  if (!Number.isFinite(x0)) return { x0: -0.5, y0: -0.5, x1: 0.5, y1: 0.5 };
  return { x0, y0, x1, y1 };
}

const median = values => {
  const s = [...values].sort((a, b) => a - b);
  return s.length ? s[s.length >> 1] : 0;
};

export class MapView {
  constructor(canvas, { tip, describe = () => null, onSelect = () => {} } = {}) {
    this.canvas = canvas;
    this.ctx = canvas.getContext('2d');
    this.tip = tip;
    this.describe = describe;
    this.onSelect = onSelect;
    this.chunks = [];
    this.pos = new Float32Array(0);
    this.screen = new Float32Array(0);
    this.shown = new Uint8Array(0);
    this.bounds = boundsOf(this.pos);
    this.request = 0;
    this.mode = 'kind';
    this.values = null;
    this.options = { path: true, labels: true, folded: true };
    this.emphasis = null;
    this.selected = null;
    this.neighbours = [];
    this.focus = new Set();
    this.hover = null;
    this.regions = [];
    this.view = { k: 1, x: 0, y: 0 };
    this.w = 0;
    this.h = 0;
    this.colours = themeColours();
    this.queued = false;
    this.resizer = new ResizeObserver(() => this.resize());
    this.resizer.observe(canvas);
    const retheme = () => {
      this.colours = themeColours();
      this.draw();
    };
    this.themeWatch = new MutationObserver(retheme);
    this.themeWatch.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme', 'class', 'style'] });
    this.schemeQuery = matchMedia('(prefers-color-scheme: dark)');
    this.schemeQuery.addEventListener?.('change', retheme);
    document.fonts?.ready.then(() => this.draw());
    this.bind();
  }

  // MARK: - Data

  setData(chunks, points) {
    this.chunks = chunks;
    this.screen = new Float32Array(chunks.length * 2);
    this.shown = new Uint8Array(chunks.length);
    this.radius = Float32Array.from(chunks, c => clamp(3.4 + Math.sqrt(c.tokens) * 0.33, 4, 11));
    // The conversation in order, through the first chunk of each entry.
    const firsts = new Map();
    for (const c of chunks) if (c.entryID && !firsts.has(c.entryID)) firsts.set(c.entryID, c.index);
    this.path = [...firsts.values()].sort((a, b) => (chunks[a].position ?? 0) - (chunks[b].position ?? 0) || a - b);
    this.selected = null;
    this.neighbours = [];
    this.emphasis = null;
    this.hover = null;
    this.regions = [];
    this.view = { k: 1, x: 0, y: 0 };
    this.animation = null;
    this.setPoints(points);
  }

  setPoints(points, { animate = false } = {}) {
    let next = orient(points);
    const smooth = animate && this.pos.length === next.length && !reducedMotion();
    if (this.pos.length === next.length && animate) next = align(next, this.pos);
    this.bounds = boundsOf(next);
    if (smooth) {
      this.animation = { from: this.pos, to: next, start: performance.now(), duration: 900 };
    } else {
      this.animation = null;
      this.pos = next;
    }
    this.draw();
  }

  /** `labels[i]` is chunk i's region; `names[id]` that region's name. */
  setRegions(labels, names) {
    const k = names.length;
    this.regions = names.map((name, id) => ({ id, name, members: [] }));
    labels.forEach((l, i) => this.regions[l]?.members.push(i));
    this.regions = this.regions.slice(0, k);
    this.draw();
  }

  setRegionNames(names) {
    names.forEach((name, id) => {
      if (this.regions[id]) this.regions[id].name = name;
    });
    this.draw();
  }

  setRequest(request) {
    this.request = request;
    this.draw();
  }

  /** 'kind', or 'rel' / 'age' with a value in [0, 1] per chunk (NaN: none). */
  setMode(mode, values = null) {
    this.mode = mode;
    this.values = values;
    this.draw();
  }

  setFocus(indices) {
    this.focus = new Set(indices);
    this.draw();
  }

  setOptions(options) {
    Object.assign(this.options, options);
    this.draw();
  }

  /** { chunks: Set, related: Set, lines: [[a, b]], rings: boolean } or null. */
  setEmphasis(emphasis) {
    this.emphasis = emphasis;
    this.draw();
  }

  setSelected(index, neighbours = []) {
    this.selected = index;
    this.neighbours = neighbours;
    this.draw();
  }

  // MARK: - View

  resize() {
    const w = this.canvas.clientWidth;
    const h = this.canvas.clientHeight;
    if (!w || !h) return;
    const dpr = Math.min(2, window.devicePixelRatio || 1);
    this.w = w;
    this.h = h;
    this.canvas.width = Math.round(w * dpr);
    this.canvas.height = Math.round(h * dpr);
    this.ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    this.paint();
  }

  frame() {
    const pad = { l: 28, r: 60, t: 28, b: 28 };
    const aw = Math.max(60, this.w - pad.l - pad.r);
    const ah = Math.max(60, this.h - pad.t - pad.b);
    const landscape = this.w >= this.h;
    const { x0, y0, x1, y1 } = this.bounds;
    const bw = (landscape ? x1 - x0 : y1 - y0) || 1;
    const bh = (landscape ? y1 - y0 : x1 - x0) || 1;
    const s = Math.min(aw / bw, ah / bh);
    return {
      s,
      landscape,
      cx: pad.l + aw / 2,
      cy: pad.t + ah / 2,
      mx: landscape ? (x0 + x1) / 2 : (y0 + y1) / 2,
      my: landscape ? (y0 + y1) / 2 : (x0 + x1) / 2,
    };
  }

  zoomAt(x, y, factor) {
    const f = this.frame();
    const k = clamp(this.view.k * factor, 0.6, 24);
    const ratio = k / this.view.k;
    this.view.x = x - f.cx - (x - f.cx - this.view.x) * ratio;
    this.view.y = y - f.cy - (y - f.cy - this.view.y) * ratio;
    this.view.k = k;
    this.hideTip();
    this.draw();
  }

  zoom(factor) {
    this.zoomAt(this.w / 2, this.h / 2, factor);
  }

  fit() {
    this.view = { k: 1, x: 0, y: 0 };
    this.draw();
  }

  // MARK: - Drawing

  draw() {
    if (this.queued) return;
    this.queued = true;
    requestAnimationFrame(() => {
      this.queued = false;
      this.paint();
    });
  }

  colourOf(i) {
    const C = this.colours;
    if (this.mode === 'kind') return C[FAMILY_COLOUR[KINDS[this.chunks[i].kind].family]];
    const v = this.values?.[i];
    if (v == null || Number.isNaN(v)) return null;
    if (this.mode === 'age') return mix(C.muted, C.ink, clamp(v, 0, 1) ** 0.9);
    return v < 0.5 ? mix(C.rel0, C.s1, v * 2) : mix(C.s1, C.rel1, (v - 0.5) * 2);
  }

  paint() {
    const { ctx, colours: C } = this;
    if (!this.w) return;
    ctx.clearRect(0, 0, this.w, this.h);
    const n = this.chunks.length;
    if (!n) return;

    if (this.animation) {
      const { from, to, start, duration } = this.animation;
      const t = clamp((performance.now() - start) / duration, 0, 1);
      const e = t < 0.5 ? 4 * t * t * t : 1 - (-2 * t + 2) ** 3 / 2;
      const pos = new Float32Array(to.length);
      for (let i = 0; i < to.length; i++) pos[i] = from[i] + (to[i] - from[i]) * e;
      this.pos = pos;
      if (t < 1) this.draw();
      else {
        this.pos = to;
        this.animation = null;
      }
    }

    const f = this.frame();
    const k = this.view.k;
    for (let i = 0; i < n; i++) {
      const a = this.pos[2 * i];
      const b = this.pos[2 * i + 1];
      const u = f.landscape ? a : b;
      const v = f.landscape ? b : a;
      this.screen[2 * i] = f.cx + (u - f.mx) * f.s * k + this.view.x;
      this.screen[2 * i + 1] = f.cy + (v - f.my) * f.s * k + this.view.y;
    }
    this.scale = clamp(k ** 0.3, 0.85, 1.8);

    const em = this.emphasis;
    const r = this.request;
    const highlighted = i => em && (em.chunks.has(i) || em.related.has(i));
    for (let i = 0; i < n; i++) {
      const p = this.chunks[i].presence[r];
      this.shown[i] = p === ABSENT ? 0 : p === FOLDED && !this.options.folded && !highlighted(i) ? 0 : 1;
    }

    if (this.options.path) this.paintPath(em ? 0.35 : 1);

    // Lines from the selection to its nearest neighbours in the full space, and those a finding draws.
    ctx.lineWidth = 1;
    if (this.selected != null && this.shown[this.selected]) {
      ctx.strokeStyle = rgba(C.ink, 0.35);
      for (const j of this.neighbours) if (this.shown[j]) this.line(this.selected, j);
    }
    if (em?.lines?.length) {
      ctx.setLineDash([4, 4]);
      ctx.strokeStyle = rgba(C.ink, 0.7);
      ctx.lineWidth = 1.25;
      for (const [a, b] of em.lines) if (this.shown[a] && this.shown[b]) this.line(a, b);
      ctx.setLineDash([]);
    }

    // Points: dimmed ones first, then the rest; folded behind masked behind sent.
    const order = [];
    for (let i = 0; i < n; i++) if (this.shown[i]) order.push(i);
    const layer = i => (em ? (highlighted(i) ? 10 : 0) : 0) + [0, 3, 2, 1][this.chunks[i].presence[r]];
    order.sort((a, b) => layer(a) - layer(b));
    for (const i of order) this.point(i, em && !highlighted(i));

    // Rings: focus, emphasis, neighbours, selection, hover.
    if (this.mode === 'rel' && !em) for (const i of this.focus) if (this.shown[i]) this.ring(i, 2.5, C.ink, 1.1);
    if (em && em.rings !== false) {
      for (const i of em.chunks) if (this.shown[i]) this.ring(i, 3.5, C.ink, 2);
      ctx.setLineDash([3, 3]);
      for (const i of em.related) if (this.shown[i] && !em.chunks.has(i)) this.ring(i, 4, C.ink, 1.5);
      ctx.setLineDash([]);
    }
    for (const j of this.neighbours) if (this.shown[j]) this.ring(j, 3, C.ink, 1.25);
    if (this.selected != null && this.shown[this.selected]) this.ring(this.selected, 4.5, C.ink, 2.5);
    if (this.hover != null && this.shown[this.hover]) this.ring(this.hover, 3.5, C.ink, 1.5);

    if (this.options.labels) this.paintLabels(f);
  }

  line(a, b) {
    const { ctx } = this;
    ctx.beginPath();
    ctx.moveTo(this.screen[2 * a], this.screen[2 * a + 1]);
    ctx.lineTo(this.screen[2 * b], this.screen[2 * b + 1]);
    ctx.stroke();
  }

  point(i, dim) {
    const { ctx, colours: C } = this;
    const x = this.screen[2 * i];
    const y = this.screen[2 * i + 1];
    if (x < -24 || y < -24 || x > this.w + 24 || y > this.h + 24) return;
    const c = this.chunks[i];
    const p = c.presence[this.request];
    const rad = this.radius[i] * this.scale * (dim ? 0.8 : 1);
    const colour = dim ? C.muted : this.colourOf(i);
    trace(ctx, KINDS[c.kind].shape, x, y, rad);
    if (!colour) {
      // No value in this colouring (prompt and tools have no age): an outline.
      ctx.lineWidth = 1.5;
      ctx.strokeStyle = rgba(C.ink2, 0.7);
      ctx.stroke();
      return;
    }
    if (p === FOLDED) {
      ctx.lineWidth = 1.5;
      ctx.strokeStyle = rgba(colour, dim ? 0.6 : 0.9);
      ctx.stroke();
      return;
    }
    if (p === MASKED) {
      ctx.fillStyle = rgba(colour, dim ? 0.2 : 0.3);
      ctx.fill();
      ctx.lineWidth = 1.5;
      ctx.strokeStyle = rgba(colour, 1);
      ctx.stroke();
      return;
    }
    ctx.fillStyle = rgba(colour, dim ? 0.7 : 1);
    ctx.fill();
    ctx.lineWidth = 1.25;
    ctx.strokeStyle = rgba(C.map, 1);
    ctx.stroke();
  }

  ring(i, gap, colour, width) {
    const { ctx } = this;
    const rad = this.radius[i] * this.scale + gap;
    ctx.beginPath();
    ctx.arc(this.screen[2 * i], this.screen[2 * i + 1], rad, 0, TAU);
    ctx.lineWidth = width;
    ctx.strokeStyle = rgba(colour, 1);
    ctx.stroke();
  }

  paintPath(strength) {
    const { ctx, colours: C } = this;
    // The latest stretch only: on a long session the whole path is a tangle.
    const visible = this.path.filter(i => this.shown[i]).slice(-80);
    const n = visible.length;
    if (n < 2) return;
    ctx.lineWidth = 1;
    for (let j = 1; j < n; j++) {
      const t = j / (n - 1);
      ctx.strokeStyle = rgba(C.ink, (0.04 + 0.3 * t ** 3) * strength);
      this.line(visible[j - 1], visible[j]);
    }
    // An arrowhead on the latest step: where the agent is now.
    const a = visible[n - 2];
    const b = visible[n - 1];
    const ax = this.screen[2 * a];
    const ay = this.screen[2 * a + 1];
    const bx = this.screen[2 * b];
    const by = this.screen[2 * b + 1];
    const len = Math.hypot(bx - ax, by - ay);
    if (len > 24) {
      const ux = (bx - ax) / len;
      const uy = (by - ay) / len;
      const tipX = bx - ux * (this.radius[b] * this.scale + 4);
      const tipY = by - uy * (this.radius[b] * this.scale + 4);
      ctx.beginPath();
      ctx.moveTo(tipX, tipY);
      ctx.lineTo(tipX - ux * 9 - uy * 4.5, tipY - uy * 9 + ux * 4.5);
      ctx.lineTo(tipX - ux * 9 + uy * 4.5, tipY - uy * 9 - ux * 4.5);
      ctx.closePath();
      ctx.fillStyle = rgba(C.ink, 0.55 * strength);
      ctx.fill();
    }
  }

  paintLabels() {
    const { ctx, colours: C } = this;
    const em = this.emphasis;
    ctx.font = '600 13px "Inter Tight", Inter, system-ui, sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.lineJoin = 'round';
    const placed = [];
    const regions = [...this.regions].sort((a, b) => b.members.length - a.members.length);
    for (const region of regions) {
      const members = region.members.filter(i => this.shown[i]);
      if (!members.length || !region.name) continue;
      const x = median(members.map(i => this.screen[2 * i]));
      const y = median(members.map(i => this.screen[2 * i + 1]));
      const width = ctx.measureText(region.name).width + 10;
      let spot = null;
      for (const dy of [0, -22, 22, -44, 44]) {
        const box = { x0: x - width / 2, x1: x + width / 2, y0: y + dy - 10, y1: y + dy + 10 };
        if (box.x0 < 4 || box.x1 > this.w - 4 || box.y0 < 4 || box.y1 > this.h - 4) continue;
        if (placed.some(o => box.x0 < o.x1 && box.x1 > o.x0 && box.y0 < o.y1 && box.y1 > o.y0)) continue;
        spot = box;
        break;
      }
      if (!spot) continue;
      placed.push(spot);
      const faded = em && em.region != null && em.region !== region.id;
      const cy = (spot.y0 + spot.y1) / 2;
      ctx.lineWidth = 4;
      ctx.strokeStyle = rgba(C.map, faded ? 0.6 : 0.92);
      ctx.strokeText(region.name, x, cy);
      ctx.fillStyle = rgba(C.ink, faded ? 0.35 : 1);
      ctx.fillText(region.name, x, cy);
    }
  }

  // MARK: - Pointer

  nearest(x, y, reach = 22) {
    let best = null;
    let bestD = reach * reach;
    for (let i = 0; i < this.chunks.length; i++) {
      if (!this.shown[i]) continue;
      const d = (this.screen[2 * i] - x) ** 2 + (this.screen[2 * i + 1] - y) ** 2;
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    return best;
  }

  setHover(i, x, y) {
    if (i !== this.hover) {
      this.hover = i;
      this.draw();
    }
    if (i == null) return this.hideTip();
    const info = this.describe(i);
    if (!info || !this.tip) return;
    const tip = this.tip;
    tip.replaceChildren();
    const title = document.createElement('b');
    title.textContent = info.title;
    const meta = document.createElement('div');
    meta.className = 'meta';
    meta.textContent = info.meta;
    const text = document.createElement('div');
    text.className = 'txt';
    text.textContent = info.text;
    tip.append(title, meta, text);
    tip.hidden = false;
    const w = tip.offsetWidth;
    const h = tip.offsetHeight;
    const left = x + 16 + w > this.w ? x - 16 - w : x + 16;
    const top = y + 16 + h > this.h ? Math.max(4, y - 16 - h) : y + 16;
    tip.style.left = `${Math.max(4, left)}px`;
    tip.style.top = `${top}px`;
  }

  hideTip() {
    if (this.tip) this.tip.hidden = true;
  }

  bind() {
    const canvas = this.canvas;
    const pointers = new Map();
    let drag = null;
    let pinch = null;
    const spread = () => {
      const [[x1, y1], [x2, y2]] = [...pointers.values()];
      return { d: Math.hypot(x2 - x1, y2 - y1) || 1, x: (x1 + x2) / 2, y: (y1 + y2) / 2 };
    };
    canvas.addEventListener('pointerdown', e => {
      canvas.setPointerCapture?.(e.pointerId);
      pointers.set(e.pointerId, [e.offsetX, e.offsetY]);
      if (pointers.size === 1) drag = { x: e.offsetX, y: e.offsetY, vx: this.view.x, vy: this.view.y, moved: false };
      if (pointers.size === 2) {
        pinch = { ...spread(), k: this.view.k, vx: this.view.x, vy: this.view.y };
        if (drag) drag.moved = true;
      }
    });
    canvas.addEventListener('pointermove', e => {
      if (pointers.has(e.pointerId)) pointers.set(e.pointerId, [e.offsetX, e.offsetY]);
      if (pinch && pointers.size === 2) {
        const now = spread();
        const f = this.frame();
        const k = clamp((pinch.k * now.d) / pinch.d, 0.6, 24);
        const ratio = k / pinch.k;
        this.view.k = k;
        this.view.x = now.x - f.cx - (pinch.x - f.cx - pinch.vx) * ratio;
        this.view.y = now.y - f.cy - (pinch.y - f.cy - pinch.vy) * ratio;
        this.hideTip();
        this.draw();
        return;
      }
      if (drag && pointers.size === 1) {
        const dx = e.offsetX - drag.x;
        const dy = e.offsetY - drag.y;
        if (!drag.moved && Math.hypot(dx, dy) > 4) {
          drag.moved = true;
          canvas.classList.add('dragging');
          this.hideTip();
        }
        if (drag.moved) {
          this.view.x = drag.vx + dx;
          this.view.y = drag.vy + dy;
          this.draw();
        }
        return;
      }
      if (e.pointerType === 'mouse') this.setHover(this.nearest(e.offsetX, e.offsetY), e.offsetX, e.offsetY);
    });
    const end = e => {
      const click = e.type === 'pointerup' && drag && !drag.moved && !pinch;
      pointers.delete(e.pointerId);
      if (pointers.size < 2) pinch = null;
      if (!pointers.size) {
        drag = null;
        canvas.classList.remove('dragging');
      }
      if (click) {
        const i = this.nearest(e.offsetX, e.offsetY, e.pointerType === 'mouse' ? 22 : 30);
        if (e.pointerType !== 'mouse') this.setHover(i, e.offsetX, e.offsetY);
        this.onSelect(i);
      }
    };
    canvas.addEventListener('pointerup', end);
    canvas.addEventListener('pointercancel', end);
    canvas.addEventListener('pointerleave', e => {
      if (e.pointerType === 'mouse' && !drag) this.setHover(null);
    });
    canvas.addEventListener('wheel', e => {
      e.preventDefault();
      this.zoomAt(e.offsetX, e.offsetY, Math.exp(-e.deltaY * (e.deltaMode ? 0.05 : 0.0018)));
    }, { passive: false });
    canvas.addEventListener('dblclick', e => this.zoomAt(e.offsetX, e.offsetY, 1.8));
  }
}
