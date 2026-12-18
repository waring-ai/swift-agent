// Places the sample's chunks once, as the page would, and writes the result to
// data/sample-layout.json, so the page can draw the sample's map before the
// embedding model has downloaded. The page checks that the chunk ids match and
// computes the layout itself when they don't.
//
//   node precompute.mjs        (after build-model.mjs and make-sample.mjs)

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { UMAP } from 'umap-js';
import { Model, Space } from '../js/embed.js';
import { readContext } from '../js/ingest.js';
import { chunkContext } from '../js/chunk.js';
import { project, regions } from '../js/layout.js';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const meaning = 0.6;

const model = new Model(
  fs.readFileSync(path.join(root, 'model/vocab.txt'), 'utf8'),
  new Uint8Array(Buffer.from(fs.readFileSync(path.join(root, 'model/potion-base-8M.int8.base64.txt'), 'utf8'), 'base64')),
);
const context = readContext(fs.readFileSync(path.join(root, 'data/sample.json'), 'utf8'), 'sample.json');
const chunks = chunkContext(context);
const space = new Space(model, chunks.map(c => c.embedText), { meaning });
const { points, method } = await project(space.vectors, { UMAP, epochs: chunks.length > 2000 ? 200 : 400 });
const n = chunks.length;
const found = regions(points, { min: Math.min(7, Math.max(3, Math.floor(n / 30))), max: 12 });

const layout = {
  meaning,
  method,
  k: found.k,
  ids: chunks.map(c => c.id),
  points: Array.from(points, x => Math.round(x * 1e4) / 1e4),
  labels: Array.from(found.labels),
};
fs.writeFileSync(path.join(root, 'data/sample-layout.json'), JSON.stringify(layout));
console.log(`wrote data/sample-layout.json: ${n} chunks, ${method}, ${found.k} regions (silhouette ${found.score.toFixed(2)})`);
