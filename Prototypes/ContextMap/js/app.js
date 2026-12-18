// Context map: reads an agent's context, cuts it into chunks, embeds them,
// places them on a plane, and points out what deserves a look.

import { readContext } from './ingest.js';
import { chunkContext, KINDS, FAMILIES, SENT, MASKED, FOLDED } from './chunk.js';
import { Model, Space, dot } from './embed.js';
import { project, regions as group } from './layout.js';
import { currentTurn, relevance, describeRegions, findings as analyse, timeline } from './analyze.js';
import { MapView, GLYPHS } from './mapview.js';

const $ = id => document.getElementById(id);
const esc = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
const fmt = n => Math.round(n).toLocaleString('en-US');
const short = n => (n >= 9950 ? `${Math.round(n / 1000)}k` : n >= 1000 ? `${(n / 1000).toFixed(1)}k` : String(Math.round(n)));
const turnName = id => (id ? id.replace(/^turn-/, 'turn ') : '');
const pause = () => new Promise(resolve => setTimeout(resolve, 0));
const clamp = (x, lo, hi) => Math.min(hi, Math.max(lo, x));

const STATE = ['not sent yet', 'sent in full', 'masked', 'folded into a summary'];
const SEVERITY = {
  critical: ['Critical', 'var(--crit)'],
  serious: ['Serious', 'var(--serious)'],
  warning: ['Warning', 'var(--warn)'],
  info: ['Note', 'var(--info)'],
};
const ONE = { section: 'prompt section', tool: 'tool definition', update: 'host update', user: 'message from the person', assistant: 'agent message', summary: 'summary', other: 'text', call: 'tool call', result: 'tool result' };
const MANY = { section: 'prompt sections', tool: 'tool definitions', update: 'host updates', user: 'messages from the person', assistant: 'agent messages', summary: 'summaries', other: 'texts', call: 'tool calls', result: 'tool results' };
const SHORT = { section: 'section', tool: 'tool', update: 'update', user: 'person', assistant: 'agent', summary: 'summary', other: 'text', call: 'call', result: 'result' };
const MAX_CHUNKS = 6000;
const UMAP = window.UMAP?.UMAP ?? (typeof window.UMAP === 'function' ? window.UMAP : null);

const S = {
  sources: [{ id: 'sample', name: 'Sample: Repo agent', text: null }],
  sourceId: 'sample',
  run: null,
  ctx: null,
  chunks: [],
  R: 0,
  request: 0,
  space: null,
  points: null,
  labels: null,
  k: 1,
  method: '',
  regions: [],
  regionNames: null,
  focusSet: [],
  rel: null,
  relRank: null,
  query: '',
  queryRank: null,
  age: null,
  findings: [],
  timeline: null,
  mode: 'kind',
  selected: null,
  finding: null,
  region: null,
  meaning: 0.6,
  tab: 'findings',
  sample: null,
  playing: null,
  layout: null,
  saved: null,
};

let modelReady = null;
let modelProgress = '';
function loadModel() {
  modelReady ??= Model.load('model', (got, total) => {
    modelProgress = `Loading the embedding model: ${(got / 1e6).toFixed(1)} of ${(total / 1e6).toFixed(1)} MB`;
    if (S.waitingForModel) status(modelProgress);
  });
  return modelReady;
}
loadModel();

const view = new MapView($('map'), {
  tip: $('tip'),
  describe: tipFor,
  onSelect: i => (i == null ? clearSelection() : select(i)),
});

// MARK: - Status

function status(text) {
  const overlay = $('overlay');
  overlay.hidden = !text;
  overlay.classList.toggle('top', !!S.points);
  overlay.firstElementChild.textContent = text ?? '';
}

function fail(message) {
  status(null);
  $('findings-lead').textContent = message;
  $('findings').replaceChildren();
}

// MARK: - Opening a context

async function openSource(id) {
  const source = S.sources.find(s => s.id === id);
  if (!source) return;
  S.sourceId = id;
  $('source').value = id;
  if (id === 'sample' && !source.text) {
    status('Reading the sample context…');
    const [text, layout] = await Promise.all([
      fetch('data/sample.json').then(r => {
        if (!r.ok) throw new Error(`The sample could not be loaded (HTTP ${r.status}).`);
        return r.text();
      }),
      fetch('data/sample-layout.json').then(r => (r.ok ? r.json() : null)).catch(() => null),
    ]);
    source.text = text;
    S.layout = layout;
  }
  await openText(source.text, source.name, id === 'sample' ? S.layout : null);
}

async function openText(text, name, layout = null) {
  const run = (S.run = {});
  stopPlay();
  const ctx = readContext(text, name);
  const chunks = chunkContext(ctx);
  if (!chunks.length) throw new Error('No text to map was found in it.');
  if (chunks.length > MAX_CHUNKS) throw new Error(`It cuts into ${fmt(chunks.length)} chunks; this page maps up to ${fmt(MAX_CHUNKS)}. Try a shorter part of the session.`);

  Object.assign(S, {
    ctx, chunks, R: ctx.requests.length, request: ctx.requests.length, space: null, points: null, labels: null, k: 1, method: '',
    regions: [], regionNames: null, rel: null, relRank: null, query: '', queryRank: null, findings: [], selected: null, finding: null, region: null,
  });
  S.focusSet = currentTurn(chunks);
  const last = Math.max(1, ...chunks.map(c => (c.entryID ? c.position : 0)));
  S.age = Float32Array.from(chunks, c => (c.entryID ? c.position / last : NaN));
  S.timeline = timeline(chunks, S.R, new Float32Array(chunks.length));
  $('focus').value = '';
  $('focus-clear').hidden = true;
  $('ask-out').replaceChildren();
  $('chunk').innerHTML = '<p class="empty">Select a point on the map, or a chunk in a list, to read it here with its nearest neighbours.</p>';
  $('count').textContent = '…';
  $('findings-lead').textContent = 'Findings appear once the chunks are embedded.';
  $('findings').replaceChildren();
  $('regions').replaceChildren();
  renderStats();
  renderTimeline();
  renderNote();
  $('mode-rel').disabled = true;

  if (layout && layout.meaning === S.meaning && layout.ids?.length === chunks.length && layout.ids.every((id, i) => id === chunks[i].id)) {
    S.points = Float32Array.from(layout.points);
    S.labels = Int32Array.from(layout.labels);
    S.k = layout.k;
    S.method = layout.method;
    S.regions = describeRegions(chunks, S.labels, S.k, c => c.presence[S.R]);
    view.setData(chunks, S.points);
    view.setRegions(S.labels, regionNames());
    view.setRequest(S.request);
    refreshColours();
    renderRegions();
  } else {
    view.setData([], new Float32Array(0));
  }

  S.waitingForModel = true;
  status(modelProgress || 'Loading the embedding model…');
  let model;
  try {
    model = await loadModel();
  } catch (error) {
    modelReady = null;
    if (run === S.run) fail(`The embedding model could not be loaded: ${error.message}. Reload the page to try again.`);
    return;
  } finally {
    S.waitingForModel = false;
  }
  if (run !== S.run) return;
  status(`Embedding ${fmt(chunks.length)} chunks…`);
  await pause();
  S.space = new Space(model, chunks.map(c => c.embedText), { meaning: S.meaning });
  if (run !== S.run) return;
  if (!S.points) {
    await place(run);
    if (run !== S.run) return;
  }
  status('Looking for findings…');
  await pause();
  analyseAll();
  status(null);
  restore();
}

/** Places the chunks with UMAP and groups them into regions. */
async function place(run, { animate = false } = {}) {
  const n = S.chunks.length;
  status(`Placing ${fmt(n)} chunks…`);
  const { points, method } = await project(S.space.vectors, {
    UMAP,
    epochs: n > 2000 ? 200 : 400,
    onProgress: p => run === S.run && status(`Placing ${fmt(n)} chunks with UMAP: ${Math.round(p * 100)}%`),
  });
  if (run !== S.run) return;
  const found = group(points, { min: clamp(Math.floor(n / 30), 3, 7), max: 12 });
  S.points = points;
  S.labels = found.labels;
  S.k = found.k;
  S.method = method;
  S.regionNames = null;
  S.regions = describeRegions(S.chunks, S.labels, S.k, c => c.presence[S.R]);
  if (animate) view.setPoints(points, { animate: true });
  else {
    view.setData(S.chunks, points);
    view.setRequest(S.request);
  }
  view.setRegions(S.labels, regionNames());
}

function regionNames() {
  return S.regions.map(r => S.regionNames?.[r.id] ?? r.label);
}

/** Relevance, findings and everything that shows them. */
function analyseAll() {
  const { chunks, space } = S;
  const vectors = space.vectors;
  S.rel = relevance(vectors, S.focusSet.map(i => vectors[i]));
  S.relRank = ranks(S.rel);
  const projectionOf = id => S.ctx.now?.get(id)?.projection ?? S.ctx.requests.at(-1)?.slots.get(id)?.projection ?? null;
  S.findings = analyse({ chunks, vectors, space, model: S.ctx, rel: S.rel, focusSet: S.focusSet, presenceAt: c => c.presence[S.R], projectionOf });
  S.timeline = timeline(chunks, S.R, S.rel);
  S.regionRel = S.regions.map(r => {
    const outside = r.members.filter(i => !S.focusSet.includes(i));
    return outside.length ? outside.reduce((s, i) => s + S.rel[i], 0) / outside.length : 1;
  });
  if (S.query) setQuery(S.query, { quiet: true });
  $('mode-rel').disabled = false;
  S.finding = null;
  view.setEmphasis(null);
  refreshColours();
  renderFindings();
  renderRegions();
  renderTimeline();
  renderStats();
  renderHow();
  if (S.selected != null) select(S.selected, { quiet: true });
}

/** Each value's rank among all of them, in [0, 1]. */
function ranks(values) {
  const order = Array.from(values, (v, i) => [v, i]).sort((a, b) => a[0] - b[0]);
  const out = new Float32Array(values.length);
  order.forEach(([, i], r) => {
    out[i] = order.length > 1 ? r / (order.length - 1) : 1;
  });
  return out;
}

// MARK: - Header, legend, notes

function renderStats() {
  const now = S.timeline?.[S.R];
  const implied = S.ctx.requests[0]?.implied;
  const items = [
    [fmt(S.chunks.length), 'chunks'],
    [S.R ? fmt(S.R) : 'none', implied ? 'requests, implied' : 'requests recorded'],
  ];
  if (now) items.push([short(now.sent + now.masked * 0.02), 'tokens in the next request'], [short(now.folded), 'tokens folded away']);
  $('stats').innerHTML = items.map(([value, label]) => `<div><b>${esc(value)}</b>${esc(label)}</div>`).join('');
}

function renderNote() {
  const note = S.ctx.note;
  $('ctx-note').textContent = note ?? `${S.ctx.title} · read as ${S.ctx.format}.`;
}

function glyph(shape, style) {
  return `<svg width="14" height="14" viewBox="0 0 14 14" aria-hidden="true" style="${style}">${GLYPHS[shape]}</svg>`;
}

function renderLegend() {
  const kinds = new Set(S.chunks.map(c => c.kind));
  const rows = [];
  if (S.mode === 'kind') {
    for (const [family, info] of Object.entries(FAMILIES)) {
      const present = info.kinds.filter(k => kinds.has(k));
      if (!present.length) continue;
      const colour = { scaffold: 'var(--s1)', dialogue: 'var(--s2)', traffic: 'var(--s3)' }[family];
      rows.push(`<div><b>${esc(info.label)}</b>${present.map(k => `<span>${glyph(KINDS[k].shape, `fill:${colour}`)}${esc(SHORT[k])}</span>`).join('')}</div>`);
    }
  } else if (S.mode === 'rel') {
    const what = S.query ? `“${S.query.length > 28 ? S.query.slice(0, 27) + '…' : S.query}”` : 'the current turn';
    rows.push(`<div><b>Nearness to ${esc(what)}</b><span>far<i class="ramp rel"></i>near</span>${S.query ? '' : `<span>${glyph('circle', 'fill:none;stroke:var(--ink);stroke-width:1.6')}in the current turn</span>`}</div>`);
  } else {
    rows.push(`<div><b>Age</b><span>older<i class="ramp age"></i>newer</span><span>${glyph('square', 'fill:none;stroke:var(--ink2);stroke-width:1.6')}prompt and tools</span></div>`);
  }
  const at = S.request === S.R ? 'In the next request' : `In request ${S.request + 1}`;
  rows.push(`<div><b>${at}</b><span>${glyph('circle', 'fill:var(--ink2)')}sent</span><span>${glyph('circle', 'fill:var(--ink2);fill-opacity:.3;stroke:var(--ink2);stroke-width:1.6')}masked</span><span>${glyph('circle', 'fill:none;stroke:var(--ink2);stroke-width:1.6')}folded</span></div>`);
  $('key-rows').innerHTML = rows.join('');
}

function renderHow() {
  $('how-chunks').textContent = `${fmt(S.chunks.length)} chunks`;
  $('how-proj').textContent = S.method ? `${S.method}, ${S.k} regions` : 'UMAP';
  $('how-find').textContent = `${S.findings.length} finding${S.findings.length === 1 ? '' : 's'}`;
}

// MARK: - Colour

function setMode(mode) {
  S.mode = mode;
  for (const m of ['kind', 'rel', 'age']) $(`mode-${m}`).setAttribute('aria-pressed', String(m === mode));
  refreshColours();
}

function refreshColours() {
  if (S.mode === 'rel') view.setMode('rel', S.queryRank ?? S.relRank);
  else if (S.mode === 'age') view.setMode('age', S.age);
  else view.setMode('kind');
  view.setFocus(S.query ? [] : S.focusSet);
  renderLegend();
}

function setQuery(text, { quiet = false, vector = null, label = null } = {}) {
  const q = (label ?? text).trim();
  if (!S.space || (!q && !vector)) {
    S.query = '';
    S.queryRank = null;
    $('focus-clear').hidden = true;
    refreshColours();
    return;
  }
  const v = vector ?? S.space.embed(q);
  const sims = S.space.vectors.map(x => dot(x, v));
  S.query = q;
  S.queryRank = ranks(sims);
  $('focus-clear').hidden = false;
  if (quiet) return;
  setMode('rel');
  showMatches(q, sims);
}

function showMatches(q, sims) {
  const top = sims.map((s, i) => [s, i]).sort((a, b) => b[0] - a[0]).slice(0, 12);
  $('chunk').innerHTML = `<p class="note">The map is coloured by nearness to this, in all 768 dimensions.</p><h2>Closest to “${esc(q.length > 60 ? q.slice(0, 59) + '…' : q)}”</h2>
    <ul class="list">${top.map(([s, i]) => chunkRow(i, s.toFixed(2))).join('')}</ul>`;
  showTab('chunk');
}

function chunkRow(i, figure) {
  const c = S.chunks[i];
  const state = c.presence[S.request];
  const mark = state === MASKED ? ', masked' : state === FOLDED ? ', folded' : '';
  return `<li><button data-chunk="${i}"><span class="t">${esc(c.title)}${c.parts > 1 ? ` (${c.part + 1}/${c.parts})` : ''}<small>${esc(mark)}</small></span><span class="n">${esc(figure)}</span></button></li>`;
}

// MARK: - Timeline

function setRequest(r) {
  S.request = clamp(r, 0, S.R);
  view.setRequest(S.request);
  renderTimeline();
  renderRegions();
  renderLegend();
  if (S.selected != null) select(S.selected, { quiet: true });
}

function renderTimeline() {
  const svg = $('tl');
  const rows = S.timeline ?? [];
  const box = svg.closest('.timeline');
  box.hidden = rows.length < 2;
  if (box.hidden) return;
  const W = svg.clientWidth || 600;
  const H = 64;
  const top = 18;
  const base = H - 17;
  const n = rows.length;
  const gap = n > 80 ? 1 : 2;
  const bw = Math.max(1, (W - gap * (n - 1)) / n);
  const max = Math.max(...rows.map(r => r.sent + r.masked + r.folded)) || 1;
  const scale = (base - top) / max;
  let out = '';
  const notes = [];
  let lastTurnX = -99;
  rows.forEach((r, i) => {
    const x = i * (bw + gap);
    const req = S.ctx.requests[i];
    const hs = r.sent * scale;
    const hm = r.masked * scale;
    const hf = r.folded * scale;
    const on = i === S.request;
    const name = i === S.R ? 'Next request' : `Request ${i + 1}`;
    const about = req ? `, ${turnName(req.turnID)}${req.round != null ? `, round ${req.round}` : ''}${req.purpose === 'compaction' ? ', compaction' : ''}` : '';
    out += `<g data-i="${i}"><title>${esc(`${name}${about}: ${fmt(r.sent)} tokens sent, ${fmt(r.masked)} masked, ${fmt(r.folded)} folded`)}</title>`;
    out += `<rect x="${x}" y="0" width="${bw + gap}" height="${H}" fill="transparent"/>`;
    let y = base;
    if (hs > 0) {
      out += `<rect x="${x}" y="${y - hs}" width="${bw}" height="${hs}" rx="1.5" fill="var(--s1)" opacity="${on ? 1 : 0.72}"/>`;
      y -= hs;
    }
    if (hm > 0.5) {
      y -= 1.5;
      out += `<rect x="${x}" y="${y - hm}" width="${bw}" height="${hm}" rx="1.5" fill="var(--s1)" opacity="${on ? 0.45 : 0.3}"/>`;
      y -= hm;
    }
    if (hf > 0.5) {
      y -= 1.5;
      out += `<rect x="${x + 0.75}" y="${y - hf + 0.75}" width="${Math.max(0.5, bw - 1.5)}" height="${Math.max(0.5, hf - 1.5)}" rx="1.5" fill="none" stroke="var(--ink2)" stroke-width="1.2" opacity="${on ? 1 : 0.6}"/>`;
    }
    if (on) out += `<rect x="${x}" y="${base + 2}" width="${bw}" height="3" rx="1" fill="var(--ink)"/>`;
    out += '</g>';
    const cx = x + bw / 2;
    if (req && (i === 0 || S.ctx.requests[i - 1].turnID !== req.turnID) && cx - lastTurnX > (lastTurnX < 0 ? 0 : 22)) {
      const label = turnName(req.turnID);
      notes.push(i === 0 ? `<text x="${x}" y="${H - 2}">${esc(label)}</text>` : `<text x="${cx}" y="${H - 2}" text-anchor="middle">${esc(label.replace('turn ', ''))}</text>`);
      lastTurnX = i === 0 ? x + 44 : cx;
    }
    if (req?.purpose === 'compaction') notes.push(`<text x="${clamp(cx, 40, W - 40)}" y="12" text-anchor="middle">compaction</text>`);
  });
  const lastX = (n - 1) * (bw + gap) + bw / 2;
  if (!S.ctx.requests.slice(-2).some(r => r.purpose === 'compaction')) notes.push(`<text x="${Math.min(lastX, W - 16)}" y="12" text-anchor="middle">next</text>`);
  svg.innerHTML = `${out}<g class="notes" fill="var(--ink2)" font-size="13">${notes.join('')}</g>`;
  svg.setAttribute('viewBox', `0 0 ${W} ${H}`);
  svg.setAttribute('aria-valuemax', String(S.R));
  svg.setAttribute('aria-valuenow', String(S.request));
  const req = S.ctx.requests[S.request];
  const left = S.request === S.R
    ? 'The next request: what the agent would send now'
    : `Request ${S.request + 1} of ${S.R}: ${turnName(req.turnID)}${req.round != null ? `, round ${req.round}` : ''}${req.purpose === 'compaction' ? ', asking for a summary' : ''}${req.implied ? ' (implied)' : ''}`;
  const r = rows[S.request];
  const right = `${fmt(r.sent)} sent · ${fmt(r.masked)} masked · ${fmt(r.folded)} folded`;
  $('tl-left').textContent = left;
  $('tl-right').textContent = right;
  svg.setAttribute('aria-valuetext', `${left}. ${right}`);
}

function requestAt(clientX) {
  const svg = $('tl');
  const rect = svg.getBoundingClientRect();
  const n = S.R + 1;
  return clamp(Math.floor(((clientX - rect.left) / rect.width) * n), 0, S.R);
}

function stopPlay() {
  if (!S.playing) return;
  clearInterval(S.playing);
  S.playing = null;
  $('play-icon').setAttribute('d', 'M4 2.5v11l9-5.5z');
  $('play').setAttribute('aria-label', 'Play through the requests');
}

function togglePlay() {
  if (S.playing) return stopPlay();
  if (S.request >= S.R) setRequest(0);
  $('play-icon').setAttribute('d', 'M3.5 2.5h3.2v11H3.5zM9.3 2.5h3.2v11H9.3z');
  $('play').setAttribute('aria-label', 'Pause');
  S.playing = setInterval(() => {
    if (S.request >= S.R) return stopPlay();
    setRequest(S.request + 1);
  }, 700);
}

// MARK: - Findings

function renderFindings() {
  const list = S.findings;
  $('count').textContent = String(list.length);
  const user = S.ctx.entries.filter(e => e.kind === 'user' && !e.folded).at(-1);
  const turn = user ? `“${user.text.replace(/\s+/g, ' ').slice(0, 90)}${user.text.length > 90 ? '…' : ''}”` : 'the latest entries';
  $('findings-lead').textContent = list.length
    ? `The next request, checked against the current turn: ${turn} Select a finding to see it on the map.`
    : `Nothing stands out in the next request. The current turn: ${turn}`;
  $('findings').innerHTML = list.map((f, i) => {
    const [label, colour] = SEVERITY[f.severity];
    const chunks = f.chunks.slice(0, 60).map(j => chunkRow(j, fmt(S.chunks[j].tokens))).join('');
    return `<article class="finding" style="--sev:${colour}">
      <button class="head" data-pick="${i}" aria-pressed="false">
        <span class="sev"><i></i>${label}</span>
        <span class="top"><span class="h">${esc(f.title)}</span>${f.tokens ? `<span class="tok">${esc(fmt(f.tokens))} <small>tokens</small></span>` : ''}</span>
      </button>
      ${f.quote ? `<blockquote>${esc(f.quote)}</blockquote>` : ''}
      <p>${esc(f.detail)}</p>
      <p class="act">${esc(f.action)}</p>
      <div class="row">
        ${f.check ? `<button class="btn small" data-check="${i}" ${S.sample ? '' : 'hidden'}>Ask Claude if the agent keeps to ${f.check.instruction.includes('\n') ? 'them' : 'it'}</button>` : ''}
        <details class="members"><summary>${f.chunks.length} chunk${f.chunks.length === 1 ? '' : 's'}</summary><ul class="list">${chunks}</ul></details>
      </div>
      <div class="answer" id="check-${i}" hidden></div>
    </article>`;
  }).join('');
}

function pickFinding(i) {
  S.finding = S.finding === i ? null : i;
  S.region = null;
  if (S.finding == null) view.setEmphasis(null);
  else {
    const f = S.findings[i];
    view.setEmphasis({ chunks: new Set(f.chunks), related: new Set(f.related), lines: f.lines ?? [], rings: f.chunks.length <= 40 });
    if (S.request !== S.R) setRequest(S.R);
    // In one column the map is above the list: bring it into view.
    if (matchMedia('(max-width: 1000px)').matches) {
      $('mapwrap').scrollIntoView({ behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth', block: 'start' });
    }
  }
  markPicked();
}

function pickRegion(id) {
  S.region = S.region === id ? null : id;
  S.finding = null;
  if (S.region == null) view.setEmphasis(null);
  else view.setEmphasis({ chunks: new Set(S.regions[id].members), related: new Set(), lines: [], rings: false, region: id });
  markPicked();
}

function markPicked() {
  document.querySelectorAll('[data-pick]').forEach(b => {
    const on = Number(b.dataset.pick) === S.finding;
    b.setAttribute('aria-pressed', String(on));
    b.closest('.finding').classList.toggle('on', on);
  });
  document.querySelectorAll('[data-region]').forEach(b => b.setAttribute('aria-pressed', String(Number(b.dataset.region) === S.region)));
}

async function checkPlan(i, button) {
  const f = S.findings[i];
  const out = $(`check-${i}`);
  const against = S.chunks[f.check.against];
  const entry = S.ctx.entries.find(e => e.id === against.entryID);
  const message = (entry?.text || against.text).slice(0, 6000);
  // What the agent did in the current turn counts as much as what it says.
  const actions = S.focusSet.map(j => S.chunks[j]).filter(c => c.kind === 'call').map(c => c.text.slice(0, 600)).join('\n').slice(0, 4000);
  const several = f.check.instruction.includes('\n');
  out.hidden = false;
  out.className = 'answer wait';
  out.textContent = 'Thinking…';
  button.disabled = true;
  try {
    const answer = await S.sample.json(`You are checking whether an AI agent still follows what the person told it earlier in a session.

Earlier the person said:
"""
${f.check.instruction}
"""
${f.check.folded ? '\nCompaction later folded that turn into a summary that does not repeat it, so the agent no longer reads it.\n' : ''}
The agent's latest message to the person:
"""
${message}
"""
${actions ? `\nThe tool calls the agent made in the current turn:\n"""\n${actions}\n"""\n` : ''}
Does the agent's latest message, and do its actions, keep to ${several ? 'these instructions' : 'this instruction'}? Judge only what the text shows. Reply with only JSON: {"verdict": "keeps" | "breaks" | "unclear", "reason": "one or two sentences that quote the words that decide it"}`);
    const verdict = { keeps: 'Keeps to it', breaks: 'Breaks it', unclear: 'Unclear' }[answer?.verdict] ?? 'Unclear';
    const head = document.createElement('b');
    head.textContent = `${verdict}. `;
    out.className = `answer ${answer?.verdict === 'breaks' ? 'bad' : ''}`;
    out.replaceChildren(head, document.createTextNode(String(answer?.reason ?? '')));
  } catch (error) {
    out.className = 'answer';
    out.textContent = sampleProblem(error);
  } finally {
    button.disabled = false;
  }
}

// MARK: - Regions

function renderRegions() {
  if (!S.regions.length) {
    $('regions').innerHTML = '<p class="empty">Regions appear once the chunks are placed.</p>';
    return;
  }
  const r = S.request;
  const names = regionNames();
  const rows = S.regions.map(reg => {
    let sent = 0;
    let masked = 0;
    let folded = 0;
    for (const i of reg.members) {
      const p = S.chunks[i].presence[r];
      const t = S.chunks[i].tokens;
      if (p === SENT) sent += t;
      else if (p === MASKED) masked += t;
      else if (p === FOLDED) folded += t;
    }
    return { reg, sent, masked, folded };
  });
  const max = Math.max(...rows.map(x => x.sent + x.masked + x.folded)) || 1;
  const total = rows.reduce((s, x) => s + x.sent, 0);
  const nearest = S.regionRel ? S.regionRel.indexOf(Math.max(...S.regionRel)) : -1;
  $('regions-total').textContent = `${S.request === S.R ? 'The next request' : `Request ${S.request + 1}`}: ${fmt(total)} tokens sent in full.`;
  rows.sort((a, b) => b.sent - a.sent || b.masked + b.folded - (a.masked + a.folded));
  $('regions').innerHTML = rows.map(({ reg, sent, masked, folded }) => {
    const kinds = Object.entries(reg.kinds).sort((a, b) => b[1] - a[1]).slice(0, 2).map(([k, n]) => `${n} ${n === 1 ? ONE[k] : MANY[k]}`).join(', ');
    const turns = reg.turns.length ? ` · ${reg.turns.length === 1 ? turnName(reg.turns[0]) : `turns ${reg.turns.map(t => t.replace('turn-', '')).join(', ')}`}` : '';
    const words = names[reg.id] !== reg.label ? ` · ${reg.words.join(', ')}` : '';
    const members = [...reg.members].sort((a, b) => S.chunks[b].tokens - S.chunks[a].tokens).slice(0, 80).map(i => chunkRow(i, fmt(S.chunks[i].tokens))).join('');
    return `<div class="regionrow">
      <button class="region" data-region="${reg.id}" aria-pressed="${S.region === reg.id}">
        <span class="name">${esc(names[reg.id])}${reg.id === nearest ? ' <small class="near">nearest the current turn</small>' : ''}</span><span class="fig">${esc(short(sent))}</span>
        <span class="words">${esc(kinds + turns + words)}</span>
        <span class="track" aria-hidden="true"><span class="sent" style="width:${(sent / max) * 100}%"></span><span class="masked" style="width:${(masked / max) * 100}%"></span><span class="folded" style="width:${(folded / max) * 100}%"></span></span>
      </button>
      <details class="members"><summary>${reg.members.length} chunks${masked ? `, ${fmt(masked)} tokens masked` : ''}${folded ? `, ${fmt(folded)} folded` : ''}</summary><ul class="list">${members}</ul></details>
    </div>`;
  }).join('');
  $('name-regions').hidden = !S.sample || !S.space;
}

async function nameRegions(button) {
  const vectors = S.space.vectors;
  const parts = S.regions.map(reg => {
    const centre = new Float32Array(vectors[0].length);
    for (const i of reg.members) for (let j = 0; j < centre.length; j++) centre[j] += vectors[i][j];
    const typical = [...reg.members].sort((a, b) => dot(vectors[b], centre) - dot(vectors[a], centre)).slice(0, 3);
    return `Region ${reg.id} (${reg.members.length} chunks; distinctive words: ${reg.words.join(', ') || 'none'}):\n`
      + typical.map(i => `- ${ONE[S.chunks[i].kind]} "${S.chunks[i].title}": ${S.chunks[i].text.replace(/\s+/g, ' ').slice(0, 280)}`).join('\n');
  });
  button.disabled = true;
  $('name-note').textContent = 'Asking Claude…';
  try {
    const answer = await S.sample.json(`These are regions of a map of an AI agent's context window. An embedding model placed similar chunks together; each chunk is a prompt section, a tool definition, a message, a tool call or a tool result. Name each region for someone scanning the map: 2 to 4 words, sentence case, specific to what its chunks are about (a file, a task, a topic), never generic like "Tool results" or "Miscellaneous".

Reply with only a JSON array with one object per region, like [{"id": 0, "name": "Masking placeholder fix"}].

${parts.join('\n\n')}`, { modelTier: 'quick' });
    if (!Array.isArray(answer)) throw { code: 'invalid_json' };
    S.regionNames = S.regions.map(reg => {
      const hit = answer.find(a => Number(a?.id) === reg.id);
      return typeof hit?.name === 'string' && hit.name.trim() ? hit.name.trim().slice(0, 42) : reg.label;
    });
    view.setRegionNames(regionNames());
    renderRegions();
    $('name-note').textContent = 'Named by Claude from each region\'s words and three typical chunks.';
  } catch (error) {
    $('name-note').textContent = sampleProblem(error);
  } finally {
    button.disabled = false;
  }
}

// MARK: - Chunks

function tipFor(i) {
  const c = S.chunks[i];
  const parts = [ONE[c.kind][0].toUpperCase() + ONE[c.kind].slice(1)];
  if (c.turnID) parts.push(`${turnName(c.turnID)}${c.round ? `, round ${c.round}` : ''}`);
  parts.push(`${fmt(c.tokens)} tokens`, STATE[c.presence[S.request]]);
  if (S.mode === 'rel' && (S.queryRank ?? S.relRank)) parts.push(nearness(i));
  return { title: `${c.title}${c.parts > 1 ? ` (${c.part + 1}/${c.parts})` : ''}`, meta: parts.join(' · '), text: c.text.slice(0, 320) };
}

function nearness(i) {
  if (!S.query && S.focusSet.includes(i)) return 'in the current turn';
  const rank = (S.queryRank ?? S.relRank)[i];
  return `nearest ${Math.max(1, Math.round((1 - rank) * 100))}%`;
}

function select(i, { quiet = false } = {}) {
  S.selected = i;
  const c = S.chunks[i];
  const vectors = S.space?.vectors;
  let neighbours = [];
  if (vectors) {
    neighbours = S.chunks
      .map((o, j) => [j, o.ref === c.ref ? -9 : dot(vectors[i], vectors[j])])
      .sort((a, b) => b[1] - a[1])
      .slice(0, 8)
      .filter(([, s]) => s > -9);
  }
  view.setSelected(i, neighbours.map(([j]) => j));
  const p = c.presence[S.request];
  const where = S.request === S.R ? 'in the next request' : `in request ${S.request + 1}`;
  const projection = p === MASKED ? (S.ctx.now?.get(c.entryID)?.projection ?? S.ctx.requests[S.request]?.slots.get(c.entryID)?.projection) : null;
  const region = S.labels ? regionNames()[S.labels[i]] : null;
  const far = j => S.points && Math.hypot(S.points[2 * i] - S.points[2 * j], S.points[2 * i + 1] - S.points[2 * j + 1]) > 0.3;
  const facts = [
    [fmt(c.tokens), 'tokens'],
    [c.turnID ? turnName(c.turnID) : 'every request', c.round ? `round ${c.round}` : c.turnID ? 'turn' : 'sent'],
    [STATE[p], where],
  ];
  if (S.relRank) facts.push([nearness(i), S.query ? 'nearness to the focus' : 'nearness to the current turn']);
  if (region) facts.push([region, 'region']);
  if (c.parts > 1) facts.push([`${c.part + 1} of ${c.parts}`, 'part']);
  $('chunk').innerHTML = `<p class="note">${esc(ONE[c.kind][0].toUpperCase() + ONE[c.kind].slice(1))} · ${esc(FAMILIES[KINDS[c.kind].family].label)}</p>
    <h2>${esc(c.title)}</h2>
    <div class="facts">${facts.map(([v, l]) => `<div><b>${esc(v)}</b>${esc(l)}</div>`).join('')}</div>
    ${projection ? `<p class="note">The model sees only: “${esc(projection)}”</p>` : ''}
    ${p === FOLDED && c.foldedBy ? '<p class="note">Compaction replaced it with a summary; the model no longer reads this text.</p>' : ''}
    <pre class="text">${esc(c.text)}</pre>
    <div class="row" style="display:flex;gap:8px;flex-wrap:wrap;margin:10px 0 16px">${vectors ? '<button class="btn small" id="focus-chunk" type="button">Colour the map by nearness to this</button>' : ''}</div>
    ${neighbours.length ? `<h3 class="sub">Nearest in the embedding</h3>
    <p class="note">Similarity in all 768 dimensions. A projection keeps most neighbours close; those it placed far apart are marked.</p>
    <ul class="list">${neighbours.map(([j, s]) => chunkRow(j, `${far(j) ? 'far on the map · ' : ''}${s.toFixed(2)}`)).join('')}</ul>` : ''}`;
  $('focus-chunk')?.addEventListener('click', () => {
    $('focus').value = '';
    setQuery('', { vector: vectors[i], label: c.title });
  });
  if (!quiet) showTab('chunk');
}

function clearSelection() {
  if (S.selected == null) return;
  S.selected = null;
  view.setSelected(null, []);
}

// MARK: - Asking Claude

let asking = null;

async function ask(question) {
  const q = question.trim();
  if (!q || !S.space || !S.sample) return;
  if (asking) asking.abort();
  const controller = (asking = new AbortController());
  const v = S.space.embed(q);
  const order = S.chunks.map((c, i) => [dot(S.space.vectors[i], v), i]).sort((a, b) => b[0] - a[0]);
  const picked = [];
  let budget = 3500;
  for (const [, i] of order) {
    const c = S.chunks[i];
    if (c.tokens > budget && picked.length) continue;
    picked.push(i);
    budget -= c.tokens;
    if (picked.length >= 16 || budget <= 0) break;
  }
  S.finding = null;
  S.region = null;
  markPicked();
  view.setEmphasis({ chunks: new Set(picked), related: new Set(), lines: [], rings: true });
  const user = S.ctx.entries.filter(e => e.kind === 'user' && !e.folded).at(-1);
  const excerpt = (i, n) => {
    const c = S.chunks[i];
    return `[${n}] ${ONE[c.kind]}: ${c.title}${c.turnID ? `, ${turnName(c.turnID)}` : ''}; in the next request: ${STATE[c.presence[S.R]]}\n"""\n${c.text.slice(0, 2400)}\n"""`;
  };
  const prompt = `You are helping someone inspect an AI agent's context window: the prompt sections, tool definitions, messages, tool calls and tool results that the agent's requests to its model contained. Answer their question from the numbered excerpts below, which were retrieved by similarity to the question. Cite excerpts by number in square brackets, like [2]. "Masked" means the next request replaces that text with a short placeholder; "folded" means compaction replaced it with a summary, so the model no longer reads it. If the excerpts don't settle the question, say what is missing. Plain text, no headings, at most 180 words.

${user ? `The current turn began with the person saying:\n"""\n${user.text.slice(0, 1500)}\n"""\n\n` : ''}Excerpts:
${picked.map((i, n) => excerpt(i, n + 1)).join('\n\n')}

Question: ${q}`;

  const item = document.createElement('div');
  item.className = 'qa';
  const head = document.createElement('p');
  head.className = 'q';
  head.textContent = q;
  const body = document.createElement('div');
  body.className = 'answer wait';
  body.textContent = 'Thinking…';
  const foot = document.createElement('p');
  foot.className = 'note';
  foot.textContent = `${picked.length} chunks sent as evidence; they are ringed on the map.`;
  item.append(head, body, foot);
  $('ask-out').prepend(item);
  const go = $('ask-go');
  go.textContent = 'Stop';
  go.dataset.stop = '1';
  try {
    const { text, truncated } = await S.sample(prompt, {
      signal: controller.signal,
      onText: ({ text }) => {
        body.className = 'answer';
        body.textContent = text;
      },
    });
    cite(body, text, picked);
    if (truncated) foot.textContent += ' The answer was cut short.';
  } catch (error) {
    body.className = 'answer';
    if (error?.text) cite(body, error.text, picked);
    else body.textContent = '';
    if (error?.code !== 'cancelled') foot.textContent = sampleProblem(error);
    else foot.textContent = 'Stopped.';
  } finally {
    if (asking === controller) {
      asking = null;
      go.textContent = 'Ask';
      delete go.dataset.stop;
    }
  }
}

/** The answer with each [n] as a button that selects that chunk. */
function cite(el, text, picked) {
  el.replaceChildren();
  for (const part of text.split(/(\[\d+(?:,\s*\d+)*\])/g)) {
    const numbers = part.match(/^\[(\d+(?:,\s*\d+)*)\]$/)?.[1].split(/,\s*/).map(Number);
    if (!numbers || numbers.some(n => !picked[n - 1] && picked[n - 1] !== 0)) {
      el.append(document.createTextNode(part));
      continue;
    }
    for (const n of numbers) {
      const b = document.createElement('button');
      b.className = 'cite';
      b.type = 'button';
      b.textContent = String(n);
      b.dataset.chunk = String(picked[n - 1]);
      b.setAttribute('aria-label', `Show excerpt ${n}: ${S.chunks[picked[n - 1]].title}`);
      el.append(b);
    }
  }
}

function sampleProblem(error) {
  const code = error?.code;
  if (['not_granted', 'sampling_disabled', 'not_declared', 'capability_disabled', 'capability_removed'].includes(code)) {
    S.sample = null;
    claudeAvailable(false);
    return 'Claude is not available in this view.';
  }
  if (code === 'rate_limited') return 'Too many questions just now. Try again in a minute.';
  if (code === 'refused') return 'Claude declined this one. Try asking it another way.';
  if (code === 'invalid_json') return 'The answer could not be read. Try again.';
  if (code === 'prompt_too_large') return 'That is too much text to send at once.';
  if (code === 'cancelled') return 'Stopped.';
  if (code === 'session_expired') return 'Sign in to Claude again, then try again.';
  return 'Claude could not be reached. Try again.';
}

function claudeAvailable(on) {
  $('tab-ask').hidden = !on;
  $('name-regions').hidden = !on || !S.space;
  document.querySelectorAll('[data-check]').forEach(b => {
    b.hidden = !on;
  });
  if (!on && S.tab === 'ask') showTab('findings');
}

function suggestions() {
  const sample = S.sourceId === 'sample';
  const list = sample
    ? ['What did the person ask for that the agent may have forgotten?', 'Which file contents is the agent working from now?', 'What happened before the compaction?']
    : ['What is the agent working on now?', 'Which instructions limit the current task?', 'What did the agent learn from its tools?'];
  $('ask-chips').innerHTML = list.map(q => `<button type="button" data-q="${esc(q)}">${esc(q)}</button>`).join('');
}

// MARK: - Tabs

function showTab(name) {
  S.tab = name;
  for (const t of ['findings', 'regions', 'chunk', 'ask']) {
    $(`tab-${t}`).setAttribute('aria-selected', String(t === name));
    $(`tab-${t}`).tabIndex = t === name ? 0 : -1;
    $(`panel-${t}`).hidden = t !== name;
  }
}

// MARK: - Loading a context

let pending = null;

function openModal() {
  pending = null;
  $('drop-name').textContent = '';
  $('load-err').hidden = true;
  $('modal').hidden = false;
  $('paste').focus();
}

function closeModal() {
  $('modal').hidden = true;
  $('load').focus();
}

async function takeFile(file) {
  if (!file) return;
  pending = { name: file.name, text: await file.text() };
  $('drop-name').textContent = `${file.name}, ${(file.size / 1024).toFixed(0)} KB`;
  $('load-err').hidden = true;
}

async function mapIt() {
  const text = pending?.text ?? $('paste').value;
  const name = pending?.name ?? 'Pasted context';
  if (!text.trim()) {
    $('load-err').textContent = 'Choose a file, drop one, or paste a context first.';
    $('load-err').hidden = false;
    return;
  }
  try {
    readContext(text, name);
  } catch (error) {
    $('load-err').textContent = `This could not be read: ${error.message}`;
    $('load-err').hidden = false;
    return;
  }
  const id = `own-${S.sources.length}`;
  S.sources.push({ id, name: `Yours: ${name}`, text });
  const option = document.createElement('option');
  option.value = id;
  option.textContent = `Yours: ${name}`;
  $('source').append(option);
  closeModal();
  $('paste').value = '';
  pending = null;
  try {
    await openSource(id);
  } catch (error) {
    fail(`This context could not be mapped: ${error.message}`);
  }
}

// MARK: - State that survives a reload

function snapshot() {
  return {
    tab: S.tab,
    mode: S.mode,
    meaning: S.meaning,
    query: S.sourceId === 'sample' ? S.query : '',
    selected: S.sourceId === 'sample' && S.selected != null ? S.chunks[S.selected]?.id : null,
    finding: S.sourceId === 'sample' ? S.finding : null,
    request: S.sourceId === 'sample' ? S.request : null,
  };
}

function restore() {
  const saved = S.saved;
  S.saved = null;
  if (!saved || S.sourceId !== 'sample') return;
  if (saved.request != null && saved.request <= S.R) setRequest(saved.request);
  if (saved.query) {
    $('focus').value = saved.query;
    setQuery(saved.query, { quiet: true });
  }
  if (saved.mode) setMode(saved.mode);
  if (saved.finding != null && S.findings[saved.finding]) pickFinding(saved.finding);
  const selected = saved.selected ? S.chunks.findIndex(c => c.id === saved.selected) : -1;
  if (selected >= 0) select(selected, { quiet: true });
  if (saved.tab && !(saved.tab === 'ask' && !S.sample)) showTab(saved.tab);
}

// MARK: - Wiring

function bind() {
  $('mode-kind').addEventListener('click', () => setMode('kind'));
  $('mode-rel').addEventListener('click', () => setMode('rel'));
  $('mode-age').addEventListener('click', () => setMode('age'));
  for (const [id, key] of [['opt-path', 'path'], ['opt-labels', 'labels'], ['opt-folded', 'folded']]) {
    $(id).addEventListener('change', e => view.setOptions({ [key]: e.target.checked }));
  }
  $('focus-form').addEventListener('submit', e => {
    e.preventDefault();
    setQuery($('focus').value);
  });
  $('focus-clear').addEventListener('click', () => {
    $('focus').value = '';
    setQuery('');
  });
  $('zin').addEventListener('click', () => view.zoom(1.4));
  $('zout').addEventListener('click', () => view.zoom(1 / 1.4));
  $('zfit').addEventListener('click', () => view.fit());

  const tl = $('tl');
  let scrubbing = false;
  tl.addEventListener('pointerdown', e => {
    scrubbing = true;
    tl.setPointerCapture?.(e.pointerId);
    stopPlay();
    setRequest(requestAt(e.clientX));
  });
  tl.addEventListener('pointermove', e => {
    if (scrubbing) {
      const r = requestAt(e.clientX);
      if (r !== S.request) setRequest(r);
    }
  });
  tl.addEventListener('pointerup', () => {
    scrubbing = false;
  });
  tl.addEventListener('pointercancel', () => {
    scrubbing = false;
  });
  tl.addEventListener('keydown', e => {
    const step = { ArrowLeft: -1, ArrowDown: -1, ArrowRight: 1, ArrowUp: 1 }[e.key];
    if (step) setRequest(S.request + step);
    else if (e.key === 'Home') setRequest(0);
    else if (e.key === 'End') setRequest(S.R);
    else return;
    e.preventDefault();
    stopPlay();
  });
  $('play').addEventListener('click', togglePlay);
  S.timelineSizer = new ResizeObserver(() => renderTimeline());
  S.timelineSizer.observe(tl);

  const tabs = ['findings', 'regions', 'chunk', 'ask'];
  for (const t of tabs) $(`tab-${t}`).addEventListener('click', () => showTab(t));
  document.querySelector('.tabs').addEventListener('keydown', e => {
    const step = { ArrowLeft: -1, ArrowRight: 1 }[e.key];
    if (!step) return;
    const shown = tabs.filter(t => !$(`tab-${t}`).hidden);
    const next = shown[(shown.indexOf(S.tab) + step + shown.length) % shown.length];
    showTab(next);
    $(`tab-${next}`).focus();
    e.preventDefault();
  });

  document.querySelector('.side').addEventListener('click', e => {
    const chunk = e.target.closest('[data-chunk]');
    if (chunk) {
      const i = Number(chunk.dataset.chunk);
      if (S.chunks[i]) select(i, { quiet: S.tab === 'chunk' && !chunk.closest('.finding') && !chunk.closest('.regionrow') && !chunk.classList.contains('cite') });
      if (!chunk.closest('#panel-chunk')) showTab('chunk');
      return;
    }
    const pick = e.target.closest('[data-pick]');
    if (pick) return pickFinding(Number(pick.dataset.pick));
    const check = e.target.closest('[data-check]');
    if (check) return checkPlan(Number(check.dataset.check), check);
    const region = e.target.closest('[data-region]');
    if (region) return pickRegion(Number(region.dataset.region));
    const q = e.target.closest('[data-q]');
    if (q) {
      $('ask-q').value = q.dataset.q;
      ask(q.dataset.q);
    }
  });
  $('name-regions').addEventListener('click', e => nameRegions(e.currentTarget));
  $('ask-form').addEventListener('submit', e => {
    e.preventDefault();
    if ($('ask-go').dataset.stop) asking?.abort();
    else ask($('ask-q').value);
  });
  $('ask-q').addEventListener('keydown', e => {
    if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) {
      e.preventDefault();
      ask($('ask-q').value);
    }
  });

  $('mix').addEventListener('input', e => {
    const m = Number(e.target.value);
    $('mix-label').textContent = `${m}% meaning, ${100 - m}% wording`;
  });
  $('mix-apply').addEventListener('click', async () => {
    if (!S.space) return;
    const run = S.run;
    S.meaning = Number($('mix').value) / 100;
    S.space.remix(S.meaning);
    await place(run, { animate: true });
    if (run !== S.run) return;
    analyseAll();
    status(null);
  });
  $('copy-code').addEventListener('click', async e => {
    const button = e.currentTarget;
    try {
      await navigator.clipboard.writeText($('code').textContent);
      button.textContent = 'Copied';
    } catch {
      const range = document.createRange();
      range.selectNodeContents($('code'));
      getSelection().removeAllRanges();
      getSelection().addRange(range);
      button.textContent = 'Selected: copy it';
    }
    setTimeout(() => {
      button.textContent = 'Copy';
    }, 1800);
  });

  $('source').addEventListener('change', e => openSource(e.target.value).catch(error => fail(error.message)));
  $('load').addEventListener('click', openModal);
  $('cancel').addEventListener('click', closeModal);
  $('modal').addEventListener('click', e => {
    if (e.target === $('modal')) closeModal();
  });
  $('map-it').addEventListener('click', mapIt);
  $('file').addEventListener('change', e => takeFile(e.target.files[0]));
  const drop = $('drop');
  drop.addEventListener('dragover', e => {
    e.preventDefault();
    drop.classList.add('over');
  });
  drop.addEventListener('dragleave', () => drop.classList.remove('over'));
  drop.addEventListener('drop', e => {
    e.preventDefault();
    drop.classList.remove('over');
    takeFile(e.dataTransfer.files[0]);
  });
  addEventListener('dragover', e => {
    if ($('modal').hidden && e.dataTransfer?.types?.includes('Files')) e.preventDefault();
  });
  addEventListener('drop', async e => {
    if (!$('modal').hidden || !e.dataTransfer?.files?.length) return;
    e.preventDefault();
    openModal();
    await takeFile(e.dataTransfer.files[0]);
  });
  document.addEventListener('click', e => {
    const menu = $('showmenu');
    if (menu.open && !menu.contains(e.target)) menu.open = false;
  });
  addEventListener('keydown', e => {
    if (e.key !== 'Escape') return;
    if ($('showmenu').open) {
      $('showmenu').open = false;
      return $('showmenu').querySelector('summary').focus();
    }
    if (!$('modal').hidden) return closeModal();
    if (S.finding != null || S.region != null) {
      S.finding = null;
      S.region = null;
      view.setEmphasis(null);
      markPicked();
    } else clearSelection();
  });

  addEventListener('claude:export', e => {
    e.detail?.setRows?.('#findings', S.findings.map(f => ({
      Severity: SEVERITY[f.severity][0],
      Finding: f.title,
      Quote: f.quote ?? '',
      Detail: f.detail,
      'What to do': f.action,
      Tokens: f.tokens ? fmt(f.tokens) : '',
    })));
    const names = regionNames();
    e.detail?.setRows?.('#regions', S.regions.map(r => ({
      Region: names[r.id],
      Words: r.words.join(', '),
      Chunks: String(r.members.length),
      Tokens: fmt(r.tokens),
      Turns: r.turns.map(turnName).join(', '),
    })));
  });
}

// MARK: - Start

async function start(saved = {}) {
  S.saved = saved && Object.keys(saved).length ? saved : null;
  if (S.saved?.meaning && S.saved.meaning !== S.meaning) {
    S.meaning = S.saved.meaning;
    $('mix').value = String(Math.round(S.meaning * 100));
    $('mix-label').textContent = `${Math.round(S.meaning * 100)}% meaning, ${Math.round(100 - S.meaning * 100)}% wording`;
  }
  bind();
  suggestions();
  window.claude?.hot?.snapshot?.(snapshot);
  window.claude?.use?.('sample').then(sample => {
    if (!sample) return;
    S.sample = sample;
    claudeAvailable(true);
  }).catch(() => {});
  try {
    await openSource('sample');
  } catch (error) {
    fail(error.message);
  }
}

if (window.claude?.hot?.ready) window.claude.hot.ready(start);
else start(window.claude?.hot?.data ?? {});
