// Reads an agent's context from the shapes it is usually kept in, into one
// model: prompt sections, tool definitions, conversation entries in order, and
// the requests that sent them, when the source records them.
//
// Read:
// - swift-agent: an encoded AgentContext (sections and entries, with what
//   compaction folded), or this page's bundle, which adds tools and requests;
// - OpenAI-style chat requests or message arrays, as swift-agent sends them;
// - Anthropic Messages requests (system, messages with content blocks, tools);
// - Claude Code session transcripts (.jsonl), where a compact boundary folds
//   everything before it;
// - anything else as plain text.

const SUMMARY_HEADER = '[CONTEXT SUMMARY CHECKPOINT]';

/** Reads `text` (from a file named `name`) as a context, or throws with a reason a person can act on. */
export function readContext(text, name = 'Pasted text') {
  const trimmed = text.trim();
  if (!trimmed) throw new Error('There is nothing to read.');
  let json;
  try {
    json = JSON.parse(trimmed);
  } catch {
    const lines = trimmed.split('\n').filter(line => line.trim());
    const parsed = [];
    for (const line of lines) {
      try {
        parsed.push(JSON.parse(line));
      } catch {
        parsed.length = 0;
        break;
      }
    }
    if (parsed.length) return fromJSONLines(parsed, name);
    return fromPlainText(trimmed, name);
  }
  return fromJSON(json, name);
}

function fromJSON(json, name) {
  if (Array.isArray(json)) {
    if (json.some(isClaudeCodeEvent)) return fromJSONLines(json, name);
    if (json.every(m => m && typeof m === 'object' && 'role' in m)) {
      return json.some(hasBlocks) ? fromAnthropic({ messages: json }, name) : fromOpenAI({ messages: json }, name);
    }
    throw new Error('This array holds neither chat messages nor transcript events.');
  }
  if (!json || typeof json !== 'object') throw new Error('This JSON is not an object or an array.');
  if (json.format === 'swift-agent.context-map/1') return fromBundle(json, name);
  if (Array.isArray(json.entries) || (Array.isArray(json.sections) && !json.messages)) return fromAgentContext(json, { name });
  if (json.context && (Array.isArray(json.context.entries) || Array.isArray(json.context.sections))) {
    return fromAgentContext(json.context, { name, tools: json.tools });
  }
  if (json.conversation && Array.isArray(json.conversation.entries)) return fromAgentContext(json.conversation, { name });
  if (Array.isArray(json.messages)) {
    const anthropic = 'system' in json || json.messages.some(hasBlocks) || (json.tools ?? []).some(t => t && 'input_schema' in t);
    return anthropic ? fromAnthropic(json, name) : fromOpenAI(json, name);
  }
  throw new Error('This JSON has no messages, entries or sections to read.');
}

// MARK: - The model

function makeModel(name, format) {
  return { title: name, note: null, format, sections: [], tools: [], entries: [], requests: [], now: null };
}

/** Numbers turns and rounds where the source had none: a person's message starts a turn, each reply a round. */
function finish(model) {
  let turn = 0;
  let round = 0;
  for (const [position, entry] of model.entries.entries()) {
    entry.position = position;
    if (entry.turnID == null) {
      if (entry.kind === 'user') {
        turn += 1;
        round = 0;
      } else if (entry.kind === 'assistant') {
        round += 1;
      }
      entry.turnID = `turn-${Math.max(1, turn)}`;
      entry.round = round;
    }
  }
  if (!model.requests.length) model.requests = impliedRequests(model.entries);
  return model;
}

/** Without recorded requests: one before each reply, sending every entry before it. */
function impliedRequests(entries) {
  const requests = [];
  for (const entry of entries) {
    if (entry.kind !== 'assistant') continue;
    const window = new Map();
    for (const earlier of entries) {
      if (earlier.position >= entry.position) break;
      window.set(earlier.id, { masked: false });
    }
    requests.push({ index: requests.length, turnID: entry.turnID, round: entry.round, purpose: 'turn', slots: window, implied: true });
  }
  return requests;
}

function entry(fields) {
  return {
    id: fields.id,
    kind: fields.kind,
    role: fields.role ?? '',
    text: fields.text ?? '',
    calls: fields.calls ?? [],
    callID: fields.callID ?? null,
    toolName: fields.toolName ?? null,
    turnID: fields.turnID ?? null,
    round: fields.round ?? null,
    folded: fields.folded ?? false,
    foldedBy: fields.foldedBy ?? null,
    title: fields.title ?? null,
    position: 0,
  };
}

function kindOfRole(role, text) {
  if (role === 'user') return text.startsWith(SUMMARY_HEADER) ? 'summary' : 'user';
  if (role === 'assistant') return 'assistant';
  if (role === 'tool') return 'toolResult';
  return 'other';
}

// MARK: - swift-agent

function fromBundle(json, name) {
  const model = fromAgentContext(json.context ?? {}, { name: json.title ?? name, tools: json.tools });
  model.note = json.note ?? null;
  model.format = 'swift-agent context, with tools and requests';
  model.compaction = json.compaction ?? null;
  const toSlots = window => new Map((window ?? []).map(slot => [slot.entryID, { masked: !!slot.masked, projection: slot.projection ?? null }]));
  if (Array.isArray(json.requests) && json.requests.length) {
    model.requests = json.requests.map((r, index) => ({ index, turnID: r.turnID, round: r.round, purpose: r.purpose ?? 'turn', slots: toSlots(r.window) }));
  }
  if (Array.isArray(json.now)) model.now = toSlots(json.now);
  return model;
}

function fromAgentContext(context, { name, tools } = {}) {
  const model = makeModel(name ?? 'Agent context', 'swift-agent AgentContext');
  for (const section of context.sections ?? []) {
    if (!section?.text) continue;
    model.sections.push({ id: String(section.id ?? `section-${model.sections.length + 1}`), kind: section.kind ?? 'instructions', title: section.title ?? null, stability: section.stability ?? null, text: section.text });
  }
  for (const [i, raw] of (context.entries ?? []).entries()) {
    const message = raw.message ?? {};
    const text = openAIText(message.content);
    const state = raw.state ?? { active: {} };
    const summarized = state.summarized ?? null;
    model.entries.push(entry({
      id: String(raw.id ?? `entry-${i + 1}`),
      kind: raw.section ? 'update' : raw.kind ?? kindOfRole(message.role, text),
      role: message.role,
      text,
      calls: (message.tool_calls ?? []).map(openAICall),
      callID: message.tool_call_id ?? null,
      toolName: message.name ?? null,
      turnID: raw.turnID ?? null,
      round: raw.round ?? null,
      folded: !!summarized || !('active' in state),
      foldedBy: summarized?.by ?? null,
      title: raw.section?.title ?? null,
    }));
  }
  model.tools = readTools(tools ?? []);
  return finish(model);
}

// MARK: - OpenAI-style

function openAIText(content) {
  if (content == null) return '';
  if (typeof content === 'string') return content;
  if (!Array.isArray(content)) return JSON.stringify(content);
  return content.map(part => {
    if (part.type === 'text') return part.text ?? '';
    if (part.type === 'image_url') return '[image]';
    if (part.type === 'file') return `[file: ${part.file?.filename ?? 'unnamed'}]`;
    if (part.type === 'x_reference') return `[${part.x_reference?.kind ?? 'file'}: ${part.x_reference?.name ?? part.x_reference?.id ?? 'reference'}]`;
    if (part.type === 'input_audio') return '[audio]';
    return '';
  }).filter(Boolean).join('\n');
}

function openAICall(call, i) {
  return { id: call.id ?? `call-${i + 1}`, name: call.function?.name ?? call.name ?? 'tool', args: parseArgs(call.function?.arguments ?? call.arguments) };
}

function parseArgs(args) {
  if (args == null) return {};
  if (typeof args !== 'string') return args;
  try {
    return JSON.parse(args);
  } catch {
    return { input: args };
  }
}

function fromOpenAI(json, name) {
  const model = makeModel(name, 'OpenAI-style chat messages');
  let n = 0;
  for (const message of json.messages) {
    const text = openAIText(message.content);
    if (message.role === 'system' || message.role === 'developer') {
      model.sections.push({ id: `system-${model.sections.length + 1}`, kind: 'instructions', title: message.role === 'developer' ? 'Developer message' : 'System prompt', stability: null, text });
      continue;
    }
    n += 1;
    model.entries.push(entry({
      id: `m${n}`,
      kind: kindOfRole(message.role, text),
      role: message.role,
      text,
      calls: (message.tool_calls ?? []).map(openAICall),
      callID: message.tool_call_id ?? null,
      toolName: message.name ?? null,
    }));
  }
  model.tools = readTools(json.tools ?? []);
  return finish(model);
}

function readTools(tools) {
  return tools.filter(Boolean).map(tool => {
    const f = tool.function ?? tool;
    return { name: f.name ?? 'tool', description: f.description ?? '', parameters: f.parameters ?? f.input_schema ?? null, isReadOnly: f.isReadOnly ?? null };
  });
}

// MARK: - Anthropic

function hasBlocks(message) {
  return Array.isArray(message?.content) && message.content.some(b => b && ['tool_use', 'tool_result', 'thinking', 'document'].includes(b.type));
}

function blockText(block) {
  if (typeof block === 'string') return block;
  if (block.type === 'text') return block.text ?? '';
  if (block.type === 'image') return '[image]';
  if (block.type === 'document') return `[document: ${block.title ?? block.source?.media_type ?? 'attached'}]`;
  return '';
}

function resultText(content) {
  if (content == null) return '';
  if (typeof content === 'string') return content;
  if (Array.isArray(content)) return content.map(blockText).filter(Boolean).join('\n');
  return JSON.stringify(content);
}

function fromAnthropic(json, name) {
  const model = makeModel(name, 'Anthropic Messages request');
  const system = typeof json.system === 'string' ? json.system : (json.system ?? []).map(blockText).join('\n\n');
  if (system) model.sections.push({ id: 'system', kind: 'instructions', title: 'System prompt', stability: null, text: system });
  addAnthropicMessages(model, json.messages);
  model.tools = readTools(json.tools ?? []);
  return finish(model);
}

function addAnthropicMessages(model, messages, extra = () => ({})) {
  const toolNames = new Map();
  for (const message of messages) {
    const blocks = typeof message.content === 'string' ? [{ type: 'text', text: message.content }] : message.content ?? [];
    const meta = extra(message);
    if (message.role === 'assistant') {
      const text = blocks.filter(b => b.type === 'text').map(b => b.text).join('\n');
      const calls = blocks.filter(b => b.type === 'tool_use').map(b => ({ id: b.id, name: b.name, args: b.input ?? {} }));
      for (const call of calls) toolNames.set(call.id, call.name);
      if (!text && !calls.length) continue;
      model.entries.push(entry({ id: meta.id ?? `m${model.entries.length + 1}`, kind: 'assistant', role: 'assistant', text, calls, folded: meta.folded }));
      continue;
    }
    for (const block of blocks.filter(b => b.type === 'tool_result')) {
      const text = resultText(block.content);
      model.entries.push(entry({ id: `${meta.id ?? 'm'}-r${model.entries.length + 1}`, kind: 'toolResult', role: 'tool', text: block.is_error ? `Error: ${text}` : text, callID: block.tool_use_id, toolName: toolNames.get(block.tool_use_id) ?? null, folded: meta.folded }));
    }
    const text = blocks.filter(b => b.type !== 'tool_result').map(blockText).filter(Boolean).join('\n');
    if (text) {
      const kind = meta.summary || text.startsWith(SUMMARY_HEADER) ? 'summary' : 'user';
      model.entries.push(entry({ id: meta.id ?? `m${model.entries.length + 1}`, kind, role: 'user', text, folded: meta.folded }));
    }
  }
}

// MARK: - Claude Code

function isClaudeCodeEvent(event) {
  return event && typeof event === 'object' && typeof event.type === 'string' && ('message' in event || 'uuid' in event || event.type === 'summary');
}

function fromJSONLines(events, name) {
  if (!events.some(isClaudeCodeEvent)) {
    if (events.every(e => e && 'role' in e)) return fromJSON(events, name);
    throw new Error('These JSON lines are not a Claude Code transcript or chat messages.');
  }
  const model = makeModel(name, 'Claude Code transcript');
  // Only the main conversation: subagents run in sidechains with their own context.
  const main = events.filter(e => !e.isSidechain && (e.type === 'user' || e.type === 'assistant' || (e.type === 'system' && e.subtype === 'compact_boundary')));
  const lastBoundary = main.findLastIndex(e => e.type === 'system');
  const messages = [];
  for (const [i, event] of main.entries()) {
    if (event.type === 'system' || event.isMeta) continue;
    const message = event.message ?? {};
    const previous = messages.at(-1);
    // One assistant reply is written as several lines, one per content block, sharing its message id.
    if (message.role === 'assistant' && previous?.role === 'assistant' && message.id && previous.id === message.id) {
      previous.content = [...toBlocks(previous.content), ...toBlocks(message.content)];
      continue;
    }
    messages.push({ role: message.role ?? event.type, content: message.content, id: message.id, uuid: event.uuid ?? `l${i}`, folded: i < lastBoundary, summary: !!event.isCompactSummary });
  }
  addAnthropicMessages(model, messages, m => ({ id: m.uuid, folded: m.folded, summary: m.summary }));
  if (!model.entries.length) throw new Error('This transcript has no messages in its main conversation.');
  const summary = model.entries.find(e => e.kind === 'summary' && !e.folded);
  if (summary) for (const e of model.entries) if (e.folded) e.foldedBy = summary.id;
  model.note = 'Claude Code does not record its system prompt or tool definitions in transcripts, so only the conversation is mapped.';
  return finish(model);
}

function toBlocks(content) {
  if (content == null) return [];
  return typeof content === 'string' ? [{ type: 'text', text: content }] : content;
}

// MARK: - Plain text

function fromPlainText(text, name) {
  const model = makeModel(name, 'Plain text');
  model.entries.push(entry({ id: 'text', kind: 'other', role: 'text', text }));
  model.note = 'Read as one document: it has no roles, tools or turns.';
  return finish(model);
}
