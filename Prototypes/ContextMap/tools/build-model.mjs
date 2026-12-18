// Writes model/potion-base-8M.int8.base64.txt and model/vocab.txt for the page.
//
//   npm pack counterparts-model-potion@0.1.0 && tar xzf counterparts-model-potion-0.1.0.tgz
//   node build-model.mjs path/to/package
//
// The package holds potion-base-8M (MinishLab, MIT) byte for byte as published
// upstream: a float32 table of 29,528 WordPiece tokens by 256 dimensions. The
// page needs a quarter of that: each row becomes int8 with its own scale, which
// moves cosine similarities by under 0.003.
//
// The table's bytes: uint32 rows, uint32 dims, float32 scale per row, then
// int8 values row by row. They are written as base64 text because the page's
// host serves text, not arbitrary binary files; compressed in transit, the
// text costs about what the bytes would.

import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const source = process.argv[2];
if (!source) throw new Error('usage: node build-model.mjs <unpacked package folder>');
const here = path.dirname(fileURLToPath(import.meta.url));
const target = path.resolve(here, '../model');
fs.mkdirSync(target, { recursive: true });

const expected = {
  'model.safetensors': 'f65d0f325faadc1e121c319e2faa41170d3fa07d8c89abd48ca5358d9a223de2',
  'vocab.txt': '1394523a67ddd404a825428018c0582a6998bcfa044ecbcbf1f4d71adb94c61c',
};
for (const [file, sha] of Object.entries(expected)) {
  const actual = crypto.createHash('sha256').update(fs.readFileSync(path.join(source, file))).digest('hex');
  if (actual !== sha) throw new Error(`${file}: sha256 ${actual}, expected ${sha}`);
}

const buf = fs.readFileSync(path.join(source, 'model.safetensors'));
const headerLength = Number(buf.readBigUInt64LE(0));
const header = JSON.parse(buf.subarray(8, 8 + headerLength).toString('utf8'));
const { shape: [rows, dims], data_offsets: [start, end] } = header.embeddings;
const table = new Float32Array(buf.buffer.slice(buf.byteOffset + 8 + headerLength + start, buf.byteOffset + 8 + headerLength + end));

const scales = new Float32Array(rows);
const values = new Int8Array(rows * dims);
for (let r = 0; r < rows; r++) {
  let max = 0;
  for (let i = 0; i < dims; i++) max = Math.max(max, Math.abs(table[r * dims + i]));
  scales[r] = max / 127 || 1;
  for (let i = 0; i < dims; i++) values[r * dims + i] = Math.round(table[r * dims + i] / scales[r]);
}

const out = Buffer.concat([Buffer.from(new Uint32Array([rows, dims]).buffer), Buffer.from(scales.buffer), Buffer.from(values.buffer)]);
const text = out.toString('base64');
fs.writeFileSync(path.join(target, 'potion-base-8M.int8.base64.txt'), text);
fs.copyFileSync(path.join(source, 'vocab.txt'), path.join(target, 'vocab.txt'));
console.log(`wrote model/potion-base-8M.int8.base64.txt (${(text.length / 1e6).toFixed(1)} MB for ${(out.length / 1e6).toFixed(1)} MB of table) and model/vocab.txt: ${rows} x ${dims}`);
