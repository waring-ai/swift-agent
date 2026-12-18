// What the vectors say about a context: how relevant each chunk is to the work
// in hand, what each region of the map is about, and findings worth acting on.

import { dot, words, isStopword } from './embed.js';
import { SENT, MASKED, FOLDED } from './chunk.js';

/** A placeholder in quotes, ending the sentence once. */
const quoted = text => (text ? `“${text}”${/[.!?]$/.test(text) ? '' : '.'}` : 'a placeholder.');

const mean = values => (values.length ? values.reduce((a, b) => a + b, 0) / values.length : 0);

/** The chunks of the latest turn the person started: what the agent is working on now. */
export function currentTurn(chunks) {
  const users = chunks.filter(c => c.kind === 'user' && !c.folded);
  const turn = users.at(-1)?.turnID ?? chunks.filter(c => c.entryID).at(-1)?.turnID;
  return chunks.filter(c => c.turnID === turn && !c.folded && c.kind !== 'summary').map(c => c.index);
}

/**
 * How close each chunk is to a focus: the mean of its three best similarities
 * to the focus vectors, so a chunk counts as relevant when it is like any part
 * of the work (the request, the plan, the code being read), not only its average.
 */
export function relevance(vectors, focus) {
  const top = Math.min(3, focus.length);
  return vectors.map(v => {
    const sims = focus.map(f => dot(v, f)).sort((a, b) => b - a);
    return mean(sims.slice(0, top));
  });
}

// Words every tool definition repeats; they name the format, not the topic.
const SCHEMA = new Set(['required', 'string', 'parameter', 'parameters', 'integer', 'boolean', 'number', 'array', 'object', 'optional', 'default', 'enum', 'description', 'properties', 'type']);

/** Each region's words, sizes and make-up. Labels are its most distinctive words (class-based TF-IDF). */
export function describeRegions(chunks, labels, k, presenceAt) {
  const regions = Array.from({ length: k }, (_, id) => ({ id, members: [], tokens: 0, sent: 0, masked: 0, folded: 0, kinds: {}, turns: new Set(), terms: new Map(), x: 0, y: 0 }));
  // A plural counts as its singular only where the context also has the singular: results -> result, but Leeds stays.
  const vocabulary = new Set();
  for (const c of chunks) for (const w of words(c.text)) vocabulary.add(w);
  const singular = w => (w.length > 4 && w.endsWith('s') && !w.endsWith('ss') && vocabulary.has(w.slice(0, -1)) ? w.slice(0, -1) : w);
  chunks.forEach((c, i) => {
    const r = regions[labels[i]];
    r.members.push(i);
    r.tokens += c.tokens;
    const p = presenceAt(c);
    if (p === SENT) r.sent += c.tokens;
    else if (p === MASKED) r.masked += c.tokens;
    else if (p === FOLDED) r.folded += c.tokens;
    r.kinds[c.kind] = (r.kinds[c.kind] ?? 0) + 1;
    if (c.turnID) r.turns.add(c.turnID);
    const seen = new Set();
    for (const raw of words(c.text)) {
      const w = singular(raw);
      if (w.length < 4 || isStopword(w) || SCHEMA.has(w) || /\d/.test(w) || seen.has(w)) continue;
      seen.add(w);
      r.terms.set(w, (r.terms.get(w) ?? 0) + 1);
    }
  });
  const across = new Map();
  for (const r of regions) for (const [w, n] of r.terms) across.set(w, (across.get(w) ?? 0) + n);
  const avg = mean(regions.map(r => [...r.terms.values()].reduce((a, b) => a + b, 0)));
  for (const r of regions) {
    const size = r.members.length || 1;
    r.words = [...r.terms]
      .filter(([, n]) => n >= Math.min(2, size))
      .map(([w, n]) => [w, (n / size) * Math.log(1 + avg / (across.get(w) ?? 1))])
      .sort((a, b) => b[1] - a[1])
      .slice(0, 4)
      .map(([w]) => w);
    r.label = r.words.slice(0, 3).join(' · ') || `Region ${r.id + 1}`;
    const [kind, count] = Object.entries(r.kinds).sort((x, y) => y[1] - x[1])[0] ?? [];
    r.mainKind = count / size >= 0.6 ? kind : null;
    r.turns = [...r.turns].sort((a, b) => parseInt(a.slice(5)) - parseInt(b.slice(5)));
    delete r.terms;
  }
  return regions;
}

const DIRECTIVE = /\b(don'?t|do not|never|must|mustn'?t|always|avoid|make sure|ensure|keep|only|without|shouldn'?t|should not|no need|stay|leave)\b/i;
const PROHIBITION = /\b(don'?t|do not|never|mustn'?t|avoid|shouldn'?t|should not|without)\b/i;

function sentences(text) {
  return text.split(/\n+|(?<=[.!?])\s+(?=[A-Z"'(])/).map(s => s.trim()).filter(s => s.length > 12);
}

/**
 * Findings, most severe first. Each names the chunks it is about, the tokens
 * at stake and what to do. `space` embeds new text (sentences) in the same space.
 */
export function findings({ chunks, vectors, space, model, rel, focusSet, presenceAt, projectionOf = () => null }) {
  const out = [];
  const inFocus = new Set(focusSet);
  const sentNow = chunks.filter(c => presenceAt(c) === SENT);
  const activeNow = chunks.filter(c => presenceAt(c) === SENT || presenceAt(c) === MASKED);
  const relOrder = chunks.filter(c => !inFocus.has(c.index) && presenceAt(c) !== FOLDED).map(c => rel[c.index]).sort((a, b) => a - b);
  const percentile = x => (relOrder.length ? relOrder.filter(r => r < x).length / relOrder.length : 0);

  // The agent's latest message in the current turn: usually its plan, or its answer.
  const latestAgent = chunks.filter(c => c.kind === 'assistant' && inFocus.has(c.index) && presenceAt(c) === SENT).at(-1);

  // 1. Instructions the person gave that compaction folded and nothing in the window still says.
  const carriers = activeNow.filter(c => ['section', 'user', 'summary', 'update'].includes(c.kind));
  const foldedEntries = new Map();
  for (const c of chunks) if (presenceAt(c) === FOLDED && ['user', 'update'].includes(c.kind)) foldedEntries.set(c.entryID, c);
  for (const [entryID, first] of foldedEntries) {
    const entry = model.entries.find(e => e.id === entryID);
    if (!entry) continue;
    for (const sentence of sentences(entry.text)) {
      if (!DIRECTIVE.test(sentence) || sentence.endsWith('?')) continue;
      const v = space.embed(sentence);
      let cover = -1;
      let coverBy = null;
      for (const c of carriers) {
        const s = dot(v, vectors[c.index]);
        if (s > cover) {
          cover = s;
          coverBy = c;
        }
      }
      if (cover >= 0.3) continue;
      let nearest = null;
      let near = -1;
      for (const c of activeNow) {
        const s = dot(v, vectors[c.index]);
        if (s > near) {
          near = s;
          nearest = c;
        }
      }
      const prohibition = PROHIBITION.test(sentence);
      const focusRel = mean(focusSet.map(i => dot(v, vectors[i])).sort((a, b) => b - a).slice(0, 3));
      out.push({
        type: 'dropped',
        severity: prohibition ? 'critical' : 'serious',
        title: prohibition ? 'A constraint was folded away' : 'An instruction was folded away',
        quote: sentence,
        detail: `The person said this in ${first.turnID?.replace('turn-', 'turn ') ?? 'an earlier turn'}. Compaction folded that turn, and nothing the model still reads as instruction says it: the closest is ${coverBy ? `${coverBy.title.toLowerCase()} (similarity ${cover.toFixed(2)})` : 'nothing'}.`
          + (nearest ? ` The nearest chunk of any kind is ${nearest.title.toLowerCase()} (${near.toFixed(2)}).` : ''),
        action: 'Restore it: keep user constraints verbatim in the summary prompt\'s USER_CONTEXT, or pin them in a memory section. With searchable history, the agent can also find it with search_context_history.',
        chunks: [first.index],
        related: nearest ? [nearest.index] : [],
        lines: nearest ? [[first.index, nearest.index]] : [],
        tokens: 0,
        score: (prohibition ? 2 : 1) + focusRel,
        relevance: focusRel,
        check: latestAgent ? { instruction: sentence, against: latestAgent.index, folded: true } : null,
      });
    }
  }

  // 2. Instructions from earlier turns that are still in the window: what the latest plan should keep to.
  const standing = [];
  const asked = new Set();
  for (const c of chunks) {
    if (c.kind !== 'user' || inFocus.has(c.index) || presenceAt(c) !== SENT || asked.has(c.entryID)) continue;
    asked.add(c.entryID);
    const entry = model.entries.find(e => e.id === c.entryID);
    for (const sentence of sentences(entry?.text ?? '')) {
      if (DIRECTIVE.test(sentence) && !sentence.endsWith('?')) standing.push({ sentence, chunk: c });
    }
  }
  if (standing.length && latestAgent) {
    const turns = [...new Set(standing.map(s => s.chunk.turnID?.replace('turn-', 'turn ')))].filter(Boolean);
    out.push({
      type: 'standing',
      severity: 'info',
      title: standing.length === 1 ? 'An instruction from an earlier turn' : `${standing.length} instructions from earlier turns`,
      quote: standing.map(s => s.sentence).join('\n'),
      detail: `The person said ${standing.length === 1 ? 'this' : 'these'} in ${turns.join(' and ') || 'an earlier turn'}. ${standing.length === 1 ? 'It is' : 'They are'} still in the window, but nothing checks the agent's latest plan against ${standing.length === 1 ? 'it' : 'them'}, and compaction could fold ${standing.length === 1 ? 'it' : 'them'} away next.`,
      action: 'Check the plan against them before the agent acts. A host can keep standing instructions in a memory section, so they outlive compaction.',
      chunks: [...new Set(standing.map(s => s.chunk.index))],
      related: [latestAgent.index],
      lines: [...new Set(standing.map(s => s.chunk.index))].map(i => [i, latestAgent.index]),
      tokens: 0,
      score: 0.6,
      check: { instruction: standing.map(s => s.sentence).join('\n'), against: latestAgent.index, folded: false },
    });
  }

  // 3. Masked results the current work needs, and whether they were fetched again.
  const maskedNow = chunks.filter(c => presenceAt(c) === MASKED);
  const byEntry = new Map();
  for (const c of maskedNow) {
    if (!byEntry.has(c.entryID)) byEntry.set(c.entryID, []);
    byEntry.get(c.entryID).push(c);
  }
  for (const group of byEntry.values()) {
    const r = Math.max(...group.map(c => rel[c.index]));
    if (percentile(r) < 0.75) continue;
    const tokens = group.reduce((s, c) => s + c.tokens, 0);
    const copies = new Set();
    const lines = [];
    for (const c of group) {
      let best = null;
      let bestSim = 0.9;
      for (const other of sentNow) {
        if (other.entryID === c.entryID) continue;
        const sim = dot(vectors[c.index], vectors[other.index]);
        if (sim > 0.9) copies.add(other.index);
        if (sim > bestSim) {
          bestSim = sim;
          best = other.index;
        }
      }
      if (best != null) lines.push([c.index, best]);
    }
    const reread = [...copies].reduce((s, i) => s + chunks[i].tokens, 0);
    const head = group[0];
    out.push({
      type: 'masked',
      severity: 'serious',
      title: copies.size ? 'Masked, then read again' : 'Masked but relevant now',
      quote: head.text.split('\n')[0].slice(0, 140),
      detail: `${head.title} from ${head.turnID?.replace('turn-', 'turn ')} is among the most relevant ${Math.round((1 - percentile(r)) * 100) || 1}% of chunks for the current work, but the model now sees only ${quoted(projectionOf(head.entryID))}`
        + (copies.size ? ` The agent fetched it again: ${reread.toLocaleString()} tokens of the current turn repeat it.` : ''),
      action: copies.size
        ? 'Raise the masking window, or exempt reads of files the current turn is editing, so the agent does not pay for them twice.'
        : 'If the agent needs it, it has to fetch it again. Exempt this tool, or raise the masking window.',
      chunks: group.map(c => c.index),
      related: [...copies],
      lines,
      tokens: tokens + reread,
      score: 1.5 + r,
      relevance: r,
    });
  }

  // 4. The same text sent more than once. Pairs are quadratic, so a long context compares its largest chunks.
  const dupGroups = [];
  const seen = new Set();
  const pool = sentNow.length > 1500 ? sentNow.filter(c => c.tokens >= 40).sort((x, y) => y.tokens - x.tokens).slice(0, 1500).sort((x, y) => x.index - y.index) : sentNow;
  for (let a = 0; a < pool.length; a++) {
    const ca = pool[a];
    if (seen.has(ca.index)) continue;
    const group = [ca.index];
    for (let b = a + 1; b < pool.length; b++) {
      const cb = pool[b];
      if (cb.entryID === ca.entryID || seen.has(cb.index)) continue;
      if (dot(vectors[ca.index], vectors[cb.index]) > 0.93) {
        group.push(cb.index);
        seen.add(cb.index);
      }
    }
    if (group.length > 1) dupGroups.push(group);
  }
  if (dupGroups.length) {
    const repeated = dupGroups.reduce((s, g) => s + g.slice(1).reduce((t, i) => t + chunks[i].tokens, 0), 0);
    if (repeated >= 50) {
      const titles = [...new Set(dupGroups.flat().map(i => chunks[i].title))];
      out.push({
        type: 'duplicate',
        severity: 'warning',
        title: 'Sent twice',
        quote: chunks[dupGroups[0][0]].text.split('\n')[0].slice(0, 140),
        detail: `${dupGroups.length} chunk${dupGroups.length === 1 ? ' is' : 's are'} in the window more than once (${titles.slice(0, 3).join(', ')}); the copies cost ${repeated.toLocaleString()} tokens on every request.`,
        action: 'Replace an earlier copy with a pointer to the later one, or let masking fold the earlier read.',
        chunks: dupGroups.flat(),
        related: [],
        tokens: repeated,
        score: 1 + repeated / 2000,
      });
    }
  }

  // 5. Tools offered on every request and never called, least related to the current work first.
  const calls = new Map();
  for (const c of chunks) if (c.kind === 'call') calls.set(c.toolName, (calls.get(c.toolName) ?? 0) + 1);
  const toolChunks = chunks.filter(c => c.kind === 'tool');
  const unused = toolChunks.filter(c => !calls.has(c.title)).sort((x, y) => rel[x.index] - rel[y.index]);
  if (unused.length && calls.size) {
    const names = [...new Set(unused.map(c => c.title))];
    const tokens = unused.reduce((s, c) => s + c.tokens, 0);
    const total = toolChunks.reduce((s, c) => s + c.tokens, 0);
    const requests = model.requests.filter(r => r.purpose !== 'compaction').length;
    out.push({
      type: 'tools',
      severity: 'warning',
      title: 'Offered on every request, never called',
      quote: names.join(', '),
      detail: `${names.length} of ${new Set(toolChunks.map(c => c.title)).size} tool definitions have not been called in ${requests} requests, and cost ${tokens.toLocaleString()} tokens (${Math.round((tokens / total) * 100)}% of all definitions) on each one. Least related to the current turn: ${names.slice(0, 3).join(', ')}.`,
      action: 'AgentToolProvider.availableTools() is asked on every round, so a provider can offer rarely used tools only when a turn calls for them. Similarity here ranks them; it is not reliable enough to drop tools on its own.',
      chunks: unused.map(c => c.index),
      related: [],
      tokens,
      score: 0.9 + tokens / 4000,
    });
  }

  // 6. What the window still carries that the current work is furthest from.
  const candidates = sentNow.filter(c => c.entryID && !inFocus.has(c.index) && c.kind !== 'summary');
  const cold = candidates.filter(c => percentile(rel[c.index]) < 0.3);
  if (cold.length) {
    const byTurn = new Map();
    for (const c of cold) {
      const key = c.turnID ?? 'other';
      if (!byTurn.has(key)) byTurn.set(key, []);
      byTurn.get(key).push(c);
    }
    const tokens = cold.reduce((s, c) => s + c.tokens, 0);
    const sent = sentNow.reduce((s, c) => s + c.tokens, 0);
    const parts = [...byTurn].map(([turn, list]) => `${turn.replace('turn-', 'turn ')} (${list.reduce((s, c) => s + c.tokens, 0).toLocaleString()})`);
    out.push({
      type: 'cold',
      severity: 'info',
      title: 'Far from the current work',
      quote: parts.join(', '),
      detail: `${cold.length} chunks, ${tokens.toLocaleString()} tokens (${Math.round((tokens / sent) * 100)}% of what the next request sends in full), are in the least relevant 30% for the current turn.`,
      action: 'Candidates to mask or summarize first when the window is tight. Check them on the map before you fold anything: relevance is similarity, not importance.',
      chunks: cold.map(c => c.index),
      related: [],
      tokens,
      score: 0.5 + tokens / 10000,
    });
  }

  // 7. Prompt order that defeats caching, as swift-agent's CacheOrderIssue checks it: the most volatile offender.
  const rank = { fixed: 0, session: 1, turn: 2, round: 3 };
  const ranked = model.sections.filter(s => s.stability in rank);
  const issues = [];
  for (const [i, s] of ranked.entries()) {
    const later = ranked.slice(i + 1).filter(o => rank[o.stability] < rank[s.stability]);
    if (later.length) issues.push({ s, i, later });
  }
  const worst = issues.sort((x, y) => rank[y.s.stability] - rank[x.s.stability] || x.i - y.i)[0];
  if (worst) {
    const { s, i, later } = worst;
    const name = x => x.title ?? x.id;
    const affected = new Set(ranked.slice(i + 1).map(a => `s:${a.id}`));
    const after = chunks.filter(c => (c.kind === 'section' && affected.has(c.ref)) || (c.entryID && presenceAt(c) === SENT));
    const tokens = after.reduce((t, c) => t + c.tokens, 0);
    out.push({
      type: 'cache',
      severity: 'warning',
      title: 'Prompt order defeats caching',
      quote: `${name(s)} (${s.stability}) comes before ${later.map(x => `${name(x)} (${x.stability})`).join(' and ')}`,
      detail: `${name(s)} changes every ${s.stability}, and providers cache only the unchanged prefix of a request, so every ${s.stability} the ${tokens.toLocaleString()} tokens after it (steadier sections and the conversation) are processed again at full price.`
        + (issues.length > 1 ? ` ${issues.length - 1} other section${issues.length > 2 ? 's are' : ' is'} out of order too.` : ''),
      action: `Move ${name(s)} after the steadier sections, or send it as an update in the conversation. swift-agent's CacheOrderIssue reports the same order in ContextOverview.`,
      chunks: chunks.filter(c => c.ref === `s:${s.id}`).map(c => c.index),
      related: chunks.filter(c => c.kind === 'section' && later.some(x => `s:${x.id}` === c.ref)).map(c => c.index),
      tokens,
      score: 0.8,
    });
  }

  const order = { critical: 0, serious: 1, warning: 2, info: 3 };
  return out.sort((a, b) => order[a.severity] - order[b.severity] || b.score - a.score);
}

/** Per request: tokens sent in full, sent masked, and folded away; and its chunks' mean relevance. */
export function timeline(chunks, requestCount, rel) {
  const rows = [];
  for (let r = 0; r <= requestCount; r++) {
    let sent = 0;
    let masked = 0;
    let folded = 0;
    let relSum = 0;
    let relN = 0;
    for (const c of chunks) {
      const p = c.presence[r];
      if (p === SENT) {
        sent += c.tokens;
        if (c.entryID) {
          relSum += rel[c.index] * c.tokens;
          relN += c.tokens;
        }
      } else if (p === MASKED) masked += c.tokens;
      else if (p === FOLDED) folded += c.tokens;
    }
    rows.push({ sent, masked, folded, relevance: relN ? relSum / relN : 0 });
  }
  return rows;
}
