// Places chunks on the plane and finds the regions they form: UMAP (umap-js)
// when it is loaded, PCA otherwise; k-means over the placed points for topics.

/** A seeded random number generator, so a context always gets the same map. */
export function rng(seed = 7) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

/** Scales points into [0, 1] on both axes, keeping their aspect, ignoring the outer 1% for the bounds. */
export function fit(points) {
  const n = points.length / 2;
  if (!n) return points;
  const xs = [];
  const ys = [];
  for (let i = 0; i < n; i++) {
    xs.push(points[2 * i]);
    ys.push(points[2 * i + 1]);
  }
  const q = (values, p) => {
    const s = [...values].sort((a, b) => a - b);
    return s[Math.min(s.length - 1, Math.max(0, Math.round(p * (s.length - 1))))];
  };
  const lo = [q(xs, 0.01), q(ys, 0.01)];
  const hi = [q(xs, 0.99), q(ys, 0.99)];
  const span = Math.max(hi[0] - lo[0], hi[1] - lo[1]) || 1;
  const out = new Float32Array(points.length);
  for (let i = 0; i < n; i++) {
    const x = (points[2 * i] - lo[0]) / span + (1 - (hi[0] - lo[0]) / span) / 2;
    const y = (points[2 * i + 1] - lo[1]) / span + (1 - (hi[1] - lo[1]) / span) / 2;
    out[2 * i] = Math.min(1.04, Math.max(-0.04, x));
    out[2 * i + 1] = Math.min(1.04, Math.max(-0.04, y));
  }
  return out;
}

/** The first two principal components, by power iteration. */
export function pca(vectors) {
  const n = vectors.length;
  const d = vectors[0]?.length ?? 0;
  const mean = new Float64Array(d);
  for (const v of vectors) for (let i = 0; i < d; i++) mean[i] += v[i] / n;
  const centred = vectors.map(v => Float64Array.from(v, (x, i) => x - mean[i]));
  const random = rng(11);
  const components = [];
  for (let c = 0; c < 2; c++) {
    let w = Float64Array.from({ length: d }, () => random() - 0.5);
    for (let iter = 0; iter < 60; iter++) {
      const next = new Float64Array(d);
      for (const v of centred) {
        let s = 0;
        for (let i = 0; i < d; i++) s += v[i] * w[i];
        for (let i = 0; i < d; i++) next[i] += s * v[i];
      }
      for (const prev of components) {
        let s = 0;
        for (let i = 0; i < d; i++) s += next[i] * prev[i];
        for (let i = 0; i < d; i++) next[i] -= s * prev[i];
      }
      const norm = Math.hypot(...next) || 1;
      w = next.map(x => x / norm);
    }
    components.push(w);
  }
  const out = new Float32Array(n * 2);
  centred.forEach((v, j) => {
    for (let c = 0; c < 2; c++) {
      let s = 0;
      for (let i = 0; i < d; i++) s += v[i] * components[c][i];
      out[2 * j + c] = s;
    }
  });
  return fit(out);
}

/**
 * UMAP over the vectors, stepping in batches so a page can show progress.
 * `UMAP` is umap-js's constructor; without it, PCA.
 */
export async function project(vectors, { UMAP, neighbors = 12, minDist = 0.12, seed = 7, epochs = 400, onProgress = () => {}, yieldEvery = 25 } = {}) {
  if (!UMAP || vectors.length < 8) return { method: 'PCA', points: pca(vectors) };
  const umap = new UMAP({ nComponents: 2, nNeighbors: Math.min(neighbors, vectors.length - 1), minDist, spread: 1, nEpochs: epochs, random: rng(seed) });
  const total = umap.initializeFit(vectors.map(v => Array.from(v)));
  for (let e = 0; e < total; e++) {
    umap.step();
    if (e % yieldEvery === 0) {
      onProgress(e / total);
      await new Promise(resolve => setTimeout(resolve, 0));
    }
  }
  onProgress(1);
  return { method: 'UMAP', points: fit(Float32Array.from(umap.getEmbedding().flat())) };
}

/** k-means over 2D points, k-means++ seeded, best of `restarts` by inertia. */
export function kmeans(points, k, seed = 3, restarts = 6) {
  const n = points.length / 2;
  const random = rng(seed);
  let best = null;
  for (let r = 0; r < restarts; r++) {
    const centres = [];
    const first = Math.floor(random() * n);
    centres.push([points[2 * first], points[2 * first + 1]]);
    while (centres.length < k) {
      const dist = new Float64Array(n);
      let total = 0;
      for (let i = 0; i < n; i++) {
        let m = Infinity;
        for (const [cx, cy] of centres) m = Math.min(m, (points[2 * i] - cx) ** 2 + (points[2 * i + 1] - cy) ** 2);
        dist[i] = m;
        total += m;
      }
      let pick = random() * total;
      let chosen = n - 1;
      for (let i = 0; i < n; i++) {
        pick -= dist[i];
        if (pick <= 0) {
          chosen = i;
          break;
        }
      }
      centres.push([points[2 * chosen], points[2 * chosen + 1]]);
    }
    const labels = new Int32Array(n);
    for (let iter = 0; iter < 50; iter++) {
      let moved = false;
      for (let i = 0; i < n; i++) {
        let bestC = 0;
        let bestD = Infinity;
        centres.forEach(([cx, cy], c) => {
          const d = (points[2 * i] - cx) ** 2 + (points[2 * i + 1] - cy) ** 2;
          if (d < bestD) {
            bestD = d;
            bestC = c;
          }
        });
        if (labels[i] !== bestC) {
          labels[i] = bestC;
          moved = true;
        }
      }
      const sums = centres.map(() => [0, 0, 0]);
      for (let i = 0; i < n; i++) {
        sums[labels[i]][0] += points[2 * i];
        sums[labels[i]][1] += points[2 * i + 1];
        sums[labels[i]][2] += 1;
      }
      sums.forEach(([sx, sy, c], j) => {
        if (c) centres[j] = [sx / c, sy / c];
      });
      if (!moved && iter > 0) break;
    }
    let inertia = 0;
    for (let i = 0; i < n; i++) inertia += (points[2 * i] - centres[labels[i]][0]) ** 2 + (points[2 * i + 1] - centres[labels[i]][1]) ** 2;
    if (!best || inertia < best.inertia) best = { labels, inertia };
  }
  return best.labels;
}

/** Mean silhouette of a labelling of 2D points. */
function silhouette(points, labels, k) {
  const n = points.length / 2;
  let total = 0;
  for (let i = 0; i < n; i++) {
    const sums = new Float64Array(k);
    const counts = new Int32Array(k);
    for (let j = 0; j < n; j++) {
      if (i === j) continue;
      sums[labels[j]] += Math.hypot(points[2 * i] - points[2 * j], points[2 * i + 1] - points[2 * j + 1]);
      counts[labels[j]] += 1;
    }
    const a = counts[labels[i]] ? sums[labels[i]] / counts[labels[i]] : 0;
    let b = Infinity;
    for (let c = 0; c < k; c++) if (c !== labels[i] && counts[c]) b = Math.min(b, sums[c] / counts[c]);
    total += b === Infinity ? 0 : (b - a) / Math.max(a, b);
  }
  return total / n;
}

/** Regions of the map: k-means with k chosen by silhouette, labels numbered by size. */
export function regions(points, { min = 4, max = 12 } = {}) {
  const n = points.length / 2;
  const upper = Math.max(1, Math.min(max, Math.floor(n / 6)));
  if (upper < min) return { k: 1, labels: new Int32Array(n) };
  // Silhouette is quadratic; above a few thousand points, judge it on a sample.
  const sample = n > 1500 ? Array.from({ length: 1500 }, (_, i) => Math.floor((i * n) / 1500)) : null;
  let best = null;
  for (let k = min; k <= upper; k++) {
    const labels = kmeans(points, k);
    let score;
    if (sample) {
      const sp = new Float32Array(sample.length * 2);
      const sl = new Int32Array(sample.length);
      sample.forEach((i, j) => {
        sp[2 * j] = points[2 * i];
        sp[2 * j + 1] = points[2 * i + 1];
        sl[j] = labels[i];
      });
      score = silhouette(sp, sl, k);
    } else {
      score = silhouette(points, labels, k);
    }
    if (!best || score > best.score + 0.01) best = { k, labels, score };
  }
  // Number regions from largest to smallest so colours and lists are stable.
  const sizes = new Array(best.k).fill(0);
  for (const l of best.labels) sizes[l] += 1;
  const order = sizes.map((s, i) => [s, i]).sort((a, b) => b[0] - a[0]).map(([, i]) => i);
  const rename = new Int32Array(best.k);
  order.forEach((old, i) => {
    rename[old] = i;
  });
  return { k: best.k, labels: best.labels.map(l => rename[l]), score: best.score };
}
