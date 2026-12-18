// Text to vectors, with no dependencies, in the browser or in Node.
//
// Each chunk gets two vectors, mixed into one:
// - meaning: potion-base-8M, a static embedding model (Model2Vec, distilled
//   from bge-base-en-v1.5). Text is split into WordPiece tokens and their rows
//   are averaged, so it costs microseconds and has no length limit.
// - wording: TF-IDF over words and character trigrams, hashed into a fixed
//   number of dimensions, so file names, identifiers and error strings pull
//   chunks together even where the model has no sense of them.

export const SEMANTIC_DIMS = 256;
export const LEXICAL_DIMS = 512;

const STOP = new Set(('a an and are as at be been but by can could did do does for from had has have he her his how i if in ' +
  'into is it its me my no not of on or our she so than that the their them then there these they this to too us was we ' +
  'were what when where which who why will with would you your yes ok also just only very more most some any all each ' +
  'one two let lets get got use used using new now here out up down over under about after before again let\'s i\'ll ' +
  'i\'m it\'s don\'t can\'t won\'t that\'s there\'s what\'s should shall may might must self true false nil null var ' +
  'func public private static return import struct init case else guard').split(' '));

/** Splits identifiers into words: applyCompaction -> apply Compaction, XCTAssertEqual -> XCT Assert Equal. */
export function splitIdentifiers(text) {
  return text.replace(/([a-z0-9])([A-Z])/g, '$1 $2').replace(/([A-Z]+)([A-Z][a-z])/g, '$1 $2').replace(/_/g, ' ');
}

/** Lower-case words of two or more letters or digits, identifiers split, for labels and lexical features. */
export function words(text) {
  return splitIdentifiers(text).toLowerCase().match(/[a-z][a-z0-9']*[a-z0-9]|[0-9]{2,}/g) ?? [];
}

export function isStopword(word) {
  return STOP.has(word);
}

function fnv(text, seed = 2166136261) {
  let h = seed >>> 0;
  for (let i = 0; i < text.length; i++) {
    h ^= text.charCodeAt(i);
    h = Math.imul(h, 16777619);
  }
  return h >>> 0;
}

export function normalize(v) {
  let s = 0;
  for (let i = 0; i < v.length; i++) s += v[i] * v[i];
  s = Math.sqrt(s);
  if (s > 0) for (let i = 0; i < v.length; i++) v[i] /= s;
  return v;
}

export function dot(a, b) {
  let s = 0;
  for (let i = 0; i < a.length; i++) s += a[i] * b[i];
  return s;
}

/** potion-base-8M: a WordPiece vocabulary and an int8 table with a scale per row. */
export class Model {
  constructor(vocabText, bytes) {
    const vocab = vocabText.split('\n');
    if (vocab.at(-1) === '') vocab.pop();
    this.ids = new Map(vocab.map((token, i) => [token, i]));
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    this.rows = view.getUint32(0, true);
    this.dims = view.getUint32(4, true);
    if (this.rows !== vocab.length || this.dims !== SEMANTIC_DIMS) throw new Error('Model and vocabulary do not match.');
    const scaleBytes = bytes.slice(8, 8 + this.rows * 4);
    this.scales = new Float32Array(scaleBytes.buffer, scaleBytes.byteOffset, this.rows);
    this.values = new Int8Array(bytes.buffer, bytes.byteOffset + 8 + this.rows * 4, this.rows * this.dims);
    this.cache = new Map();
    // Punctuation and bare digits carry form, not meaning; in code they swamp the words.
    this.skip = new Uint8Array(this.rows);
    for (const [token, id] of this.ids) if (id < 5 || /^(##)?[^\p{L}]+$/u.test(token)) this.skip[id] = 1;
  }

  /** The table's bytes from the base64 text the page ships them in. */
  static decode(base64) {
    if (typeof Uint8Array.fromBase64 === 'function') return Uint8Array.fromBase64(base64.trim());
    const binary = atob(base64.trim());
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    return bytes;
  }

  /** Loads the model from `base`, reporting bytes received. */
  static async load(base, onProgress = () => {}) {
    const total = { vocab: 219690, table: 10236384 };
    let received = 0;
    const report = () => onProgress(received, total.vocab + total.table);
    const read = async url => {
      const response = await fetch(url);
      if (!response.ok) throw new Error(`${url}: HTTP ${response.status}`);
      if (!response.body?.getReader) {
        const buffer = new Uint8Array(await response.arrayBuffer());
        received += buffer.length;
        report();
        return buffer;
      }
      const reader = response.body.getReader();
      const parts = [];
      let size = 0;
      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        parts.push(value);
        size += value.length;
        received += value.length;
        report();
      }
      // Sized by what arrived: a compressed response's content-length is smaller than its body.
      const buffer = new Uint8Array(size);
      let offset = 0;
      for (const part of parts) {
        buffer.set(part, offset);
        offset += part.length;
      }
      return buffer;
    };
    const [vocab, table] = await Promise.all([read(`${base}/vocab.txt`), read(`${base}/potion-base-8M.int8.base64.txt`)]);
    const decoder = new TextDecoder();
    return new Model(decoder.decode(vocab), Model.decode(decoder.decode(table)));
  }

  /** WordPiece ids, as BERT's uncased tokenizer gives them, after splitting identifiers into words. */
  tokenize(text) {
    const cleaned = splitIdentifiers(text).normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
    const pieces = cleaned.match(/[\p{L}\p{N}]+|[^\s\p{L}\p{N}]/gu) ?? [];
    const out = [];
    for (const word of pieces) {
      const cached = this.cache.get(word);
      if (cached) {
        for (const id of cached) out.push(id);
        continue;
      }
      const ids = this.wordpiece(word);
      if (this.cache.size < 50000) this.cache.set(word, ids);
      for (const id of ids) out.push(id);
    }
    return out;
  }

  wordpiece(word) {
    if (word.length > 100) return [];
    const ids = [];
    let start = 0;
    while (start < word.length) {
      let end = word.length;
      let found = -1;
      while (start < end) {
        const id = this.ids.get((start > 0 ? '##' : '') + word.slice(start, end));
        if (id !== undefined) {
          found = id;
          break;
        }
        end -= 1;
      }
      if (found < 0) return [];
      ids.push(found);
      start = end;
    }
    return ids;
  }

  /** The mean of the text's token rows, unit length; zeros when no token is known. */
  embed(text) {
    const v = new Float32Array(this.dims);
    let n = 0;
    for (const id of this.tokenize(text)) {
      if (this.skip[id]) continue; // special tokens, punctuation, digits
      const scale = this.scales[id];
      const row = id * this.dims;
      for (let i = 0; i < this.dims; i++) v[i] += this.values[row + i] * scale;
      n += 1;
    }
    return n ? normalize(v) : v;
  }
}

/** Words and character trigrams of words, for the wording half. */
function lexicalTerms(text) {
  const terms = [];
  for (const word of words(text)) {
    if (!STOP.has(word)) terms.push(word);
    const padded = `<${word}>`;
    for (let i = 0; i + 3 <= padded.length; i++) terms.push('#' + padded.slice(i, i + 3));
  }
  return terms;
}

function counts(terms) {
  const map = new Map();
  for (const term of terms) map.set(term, (map.get(term) ?? 0) + 1);
  return map;
}

/**
 * The vectors of one context's chunks. Meaning is centred on the context's own
 * mean, since static embeddings share a common direction that would otherwise
 * make everything look alike; wording is weighted by the context's own
 * inverse document frequencies. Queries are embedded the same way.
 */
export class Space {
  constructor(model, texts, { meaning = 0.6 } = {}) {
    this.model = model;
    this.meaning = meaning;
    this.semantic = texts.map(text => model.embed(text));
    const n = texts.length;
    this.mean = new Float32Array(SEMANTIC_DIMS);
    for (const v of this.semantic) for (let i = 0; i < SEMANTIC_DIMS; i++) this.mean[i] += v[i] / Math.max(1, n);
    this.termCounts = texts.map(text => counts(lexicalTerms(text)));
    this.df = new Map();
    for (const c of this.termCounts) for (const term of c.keys()) this.df.set(term, (this.df.get(term) ?? 0) + 1);
    this.n = n;
    this.vectors = texts.map((_, i) => this.combine(this.semantic[i], this.termCounts[i]));
  }

  idf(term) {
    return Math.log((1 + this.n) / (1 + (this.df.get(term) ?? 0))) + 1;
  }

  lexical(termCounts) {
    const v = new Float32Array(LEXICAL_DIMS);
    for (const [term, count] of termCounts) {
      const weight = (1 + Math.log(count)) * this.idf(term) * (term[0] === '#' ? 0.5 : 1);
      const h1 = fnv(term);
      const h2 = fnv(term, 0x9747b28c);
      v[h1 % LEXICAL_DIMS] += h1 & 0x80000000 ? weight : -weight;
      v[h2 % LEXICAL_DIMS] += h2 & 0x80000000 ? weight : -weight;
    }
    return normalize(v);
  }

  combine(semantic, termCounts) {
    const centred = new Float32Array(SEMANTIC_DIMS);
    for (let i = 0; i < SEMANTIC_DIMS; i++) centred[i] = semantic[i] - this.mean[i];
    normalize(centred);
    const lexical = this.lexical(termCounts);
    const a = Math.sqrt(this.meaning);
    const b = Math.sqrt(1 - this.meaning);
    const v = new Float32Array(SEMANTIC_DIMS + LEXICAL_DIMS);
    for (let i = 0; i < SEMANTIC_DIMS; i++) v[i] = centred[i] * a;
    for (let i = 0; i < LEXICAL_DIMS; i++) v[SEMANTIC_DIMS + i] = lexical[i] * b;
    return normalize(v);
  }

  /** A query or any other text, in this space. */
  embed(text) {
    return this.combine(this.model.embed(text), counts(lexicalTerms(text)));
  }

  /** The same chunks with another mix of meaning and wording. */
  remix(meaning) {
    this.meaning = meaning;
    this.vectors = this.semantic.map((v, i) => this.combine(v, this.termCounts[i]));
  }
}
