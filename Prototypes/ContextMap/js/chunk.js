// Cuts a context into the pieces the map plots: each prompt section, each tool
// definition, each message and each tool call, with long ones split into
// chunks of about CHUNK_TOKENS. Every chunk keeps what it came from and, for
// each request, whether that request sent it in full, masked, or not at all.

export const CHUNK_TOKENS = 110;

/** Estimated tokens: UTF-8 bytes / 4, swift-agent's default ContextMeasure. */
export function tokensOf(text) {
  let bytes = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i);
    if (c < 0x80) bytes += 1;
    else if (c < 0x800) bytes += 2;
    else if (c >= 0xd800 && c <= 0xdbff) {
      bytes += 4;
      i += 1;
    } else bytes += 3;
  }
  return Math.ceil(bytes / 4);
}

/** The three families the map colours by, and the kinds in each. */
export const FAMILIES = {
  scaffold: { label: 'Prompt and tools', kinds: ['section', 'tool', 'update'] },
  dialogue: { label: 'Conversation', kinds: ['user', 'assistant', 'summary', 'other'] },
  traffic: { label: 'Tool calls and results', kinds: ['call', 'result'] },
};

export const KINDS = {
  section: { label: 'Prompt section', family: 'scaffold', shape: 'diamond' },
  tool: { label: 'Tool definition', family: 'scaffold', shape: 'square' },
  update: { label: 'Host update', family: 'scaffold', shape: 'triangleDown' },
  user: { label: 'Person', family: 'dialogue', shape: 'triangle' },
  assistant: { label: 'Agent', family: 'dialogue', shape: 'circle' },
  summary: { label: 'Summary', family: 'dialogue', shape: 'star' },
  other: { label: 'Text', family: 'dialogue', shape: 'circle' },
  call: { label: 'Tool call', family: 'traffic', shape: 'triangleRight' },
  result: { label: 'Tool result', family: 'traffic', shape: 'circle' },
};

/** Presence of a chunk in one request. */
export const ABSENT = 0;
export const SENT = 1;
export const MASKED = 2;
export const FOLDED = 3;

/** Splits text into pieces of about `max` tokens, at blank lines, then lines, then sentences. */
export function split(text, max = CHUNK_TOKENS) {
  if (tokensOf(text) <= max * 1.35) return [text];
  const lines = text.split('\n');
  const pieces = [];
  let current = [];
  let size = 0;
  const flush = () => {
    if (current.length) pieces.push(current.join('\n'));
    current = [];
    size = 0;
  };
  for (const line of lines) {
    const t = tokensOf(line) + 1;
    if (t > max) {
      flush();
      for (const part of splitLine(line, max)) pieces.push(part);
      continue;
    }
    const blank = !line.trim();
    if (size + t > max || (blank && size > max * 0.6)) flush();
    if (blank && !current.length) continue;
    current.push(line);
    size += t;
  }
  flush();
  // Fold a small last piece into the one before it.
  if (pieces.length > 1 && tokensOf(pieces.at(-1)) < max * 0.3) {
    const last = pieces.pop();
    pieces[pieces.length - 1] += '\n' + last;
  }
  return pieces;
}

function splitLine(line, max) {
  const sentences = line.match(/[^.!?]+[.!?]+["')\]]*\s*|[^.!?]+$/g) ?? [line];
  const out = [];
  let current = '';
  for (const sentence of sentences) {
    if (tokensOf(current + sentence) > max && current) {
      out.push(current.trim());
      current = '';
    }
    if (tokensOf(sentence) > max) {
      for (let i = 0; i < sentence.length; i += max * 4) out.push(sentence.slice(i, i + max * 4));
    } else {
      current += sentence;
    }
  }
  if (current.trim()) out.push(current.trim());
  return out;
}

function describeArgs(args) {
  if (args == null || typeof args !== 'object') return String(args ?? '');
  return Object.entries(args).map(([key, value]) => {
    const text = typeof value === 'string' ? JSON.stringify(value.length > 400 ? value.slice(0, 400) + '…' : value) : JSON.stringify(value);
    return `${key}: ${text}`;
  }).join(', ');
}

function describeTool(tool) {
  const lines = [`${tool.name}: ${tool.description}`];
  const props = tool.parameters?.properties ?? {};
  const required = new Set(tool.parameters?.required ?? []);
  const params = Object.entries(props).map(([key, p]) => {
    const type = p.type ?? (p.enum ? 'enum' : 'value');
    return `${key} (${type}${required.has(key) ? ', required' : ''})${p.description ? ': ' + p.description : ''}${p.enum ? ' One of ' + p.enum.join(', ') + '.' : ''}`;
  });
  if (params.length) lines.push('Parameters: ' + params.join(' '));
  return lines.join('\n');
}

const firstLine = text => text.split('\n', 1)[0];

/** What is embedded: the text without the line numbers a file read puts before each line. */
function forEmbedding(text) {
  return text.replace(/^ {0,6}\d+\t/gm, '');
}

/** The chunks of `model`, in order: sections, tools, then the conversation. */
export function chunkContext(model) {
  const chunks = [];
  const R = model.requests.length; // presence index R is "now", the next request
  const always = new Uint8Array(R + 1).fill(SENT);

  const add = (fields, pieces) => {
    pieces.forEach((text, part) => {
      chunks.push({
        index: chunks.length,
        id: `${fields.ref}#${part}`,
        part,
        parts: pieces.length,
        text,
        tokens: tokensOf(text),
        embedText: forEmbedding(part > 0 && fields.context ? `${fields.context}\n${text}` : text),
        ...fields,
      });
    });
  };

  for (const section of model.sections) {
    add({ ref: `s:${section.id}`, kind: 'section', sub: section.kind, title: section.title || section.id, source: section, presence: always, position: -1 }, split(section.text));
  }
  for (const tool of model.tools) {
    const first = chunks.length;
    add({ ref: `t:${tool.name}`, kind: 'tool', title: tool.name, source: tool, presence: always, position: -1 }, split(describeTool(tool), CHUNK_TOKENS * 2));
    // A definition costs what its JSON costs on every request; share that among its chunks.
    const sent = tokensOf(JSON.stringify({ name: tool.name, description: tool.description, parameters: tool.parameters }));
    const shown = chunks.slice(first).reduce((sum, c) => sum + c.tokens, 0) || 1;
    for (const c of chunks.slice(first)) c.tokens = Math.max(1, Math.round((c.tokens * sent) / shown));
  }

  const presenceOf = entry => {
    const p = new Uint8Array(R + 1);
    let seen = false;
    for (let r = 0; r < R; r++) {
      const slot = model.requests[r].slots.get(entry.id);
      if (slot) {
        p[r] = slot.masked ? MASKED : SENT;
        seen = true;
      } else if (seen) {
        p[r] = FOLDED;
      }
    }
    if (entry.folded) p[R] = FOLDED;
    else {
      const slot = model.now?.get(entry.id);
      p[R] = slot?.masked ? MASKED : SENT;
      if (!model.now && R > 0 && model.requests[R - 1].slots.get(entry.id)?.masked) p[R] = MASKED;
    }
    // Folded without ever being sent in a recorded request: show it folded throughout.
    if (entry.folded && !seen) p.fill(FOLDED);
    return p;
  };

  const turnLabel = entry => (entry.turnID ? entry.turnID.replace('turn-', 'turn ') : '');
  for (const entry of model.entries) {
    const presence = presenceOf(entry);
    const base = { position: entry.position, turnID: entry.turnID, round: entry.round, entryID: entry.id, folded: entry.folded, foldedBy: entry.foldedBy, presence };
    if (entry.kind === 'assistant') {
      if (entry.text.trim()) add({ ...base, ref: `e:${entry.id}`, kind: 'assistant', title: `Agent, ${turnLabel(entry)}` }, split(entry.text));
      for (const call of entry.calls) {
        add({ ...base, ref: `c:${call.id}`, kind: 'call', callID: call.id, toolName: call.name, title: `${call.name} call` }, [`${call.name}(${describeArgs(call.args)})`]);
      }
      continue;
    }
    if (entry.kind === 'toolResult') {
      const text = entry.text || '(empty result)';
      add({ ...base, ref: `e:${entry.id}`, kind: 'result', callID: entry.callID, toolName: entry.toolName, title: `${entry.toolName ?? 'tool'} result`, context: `${entry.toolName ?? 'tool'}: ${firstLine(text).slice(0, 160)}` }, split(text));
      continue;
    }
    const kind = ['user', 'summary', 'update'].includes(entry.kind) ? entry.kind : 'other';
    const titles = { user: `Person, ${turnLabel(entry)}`, summary: 'Compaction summary', update: entry.title ?? 'Host update', other: 'Text' };
    add({ ...base, ref: `e:${entry.id}`, kind, title: titles[kind] }, split(entry.text || '(empty)'));
  }
  return chunks;
}
