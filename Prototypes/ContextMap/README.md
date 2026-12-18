# Context map

A prototype that draws an agent's context as a map. Every prompt section, tool
definition, message, tool call and tool result is cut into chunks, embedded, and
projected onto a plane with UMAP, so related content lands together in labelled
regions. A timeline steps through the requests the agent made, showing what each
one sent in full, masked, or folded into a summary. Findings point at what
deserves a look in the next request.

It runs entirely in the browser, with no build step: plain ES modules, a static
embedding model fetched from the page's own folder, and umap-js from a CDN.

## Run it

The embedding model is not committed (it is 7.7 MB). Build it once from the npm
package that carries potion-base-8M:

```sh
cd Prototypes/ContextMap/tools
npm install                                   # umap-js, for precompute.mjs
npm pack counterparts-model-potion@0.1.0
tar xzf counterparts-model-potion-0.1.0.tgz   # unpacks into ./package
node build-model.mjs package                  # writes the table and vocab.txt to ../model
cd .. && python3 -m http.server 8000          # then open http://localhost:8000
```

`build-model.mjs` checks the package's SHA-256 digests before it writes
anything. The other scripts regenerate the sample:

- `make-sample.mjs` writes `data/sample.json`, a made-up session of a coding
  agent working in this repository, in swift-agent's own shapes. Its tool
  results quote the repository's real source.
- `precompute.mjs` writes `data/sample-layout.json`, the sample's UMAP layout
  and regions, so the page can draw the sample before the model has loaded. The
  page checks the chunk ids and lays the context out itself when they differ.

## What it reads

- an encoded `AgentContext` (the Gallery's Export), or this page's bundle
  format (`swift-agent.context-map/1`), which adds tool definitions and each
  request's `ContextWindow`;
- OpenAI-style chat requests or message arrays, with tools;
- Anthropic Messages requests: system, messages with content blocks, tools;
- Claude Code session transcripts (`.jsonl`), where a compact boundary folds
  what came before it;
- anything else, as plain text.

Without recorded windows, it assumes one request before each reply, sending
everything before it.

## How it works

| Step | Module | What it does |
| --- | --- | --- |
| Read | `js/ingest.js` | Turns any of the formats above into sections, tools, entries and requests. |
| Chunk | `js/chunk.js` | Cuts each item into chunks of about 110 tokens and records, per request, whether each chunk was sent in full, masked, or folded. |
| Embed | `js/embed.js` | 768 dimensions: 256 of meaning from potion-base-8M (WordPiece token vectors averaged, centred on the context's mean) and 512 of wording (hashed TF-IDF over words and character trigrams, so identifiers and file names count). |
| Place | `js/layout.js` | UMAP to two dimensions (PCA if umap-js is missing), then k-means regions with k chosen by silhouette. |
| Analyse | `js/analyze.js` | Relevance to the current turn, region labels by class-based TF-IDF, and the findings. |
| Draw | `js/mapview.js`, `js/app.js` | The canvas map, timeline, panels, and the optional Ask Claude features. |

Relevance is the mean of a chunk's three best cosine similarities to the chunks
of the current turn. The findings:

- **A constraint was folded away**: a directive sentence from a turn that
  compaction folded, when nothing the model still reads as instruction is close
  to it.
- **Instructions from earlier turns**: directives still in the window, which
  the latest plan should keep to.
- **Masked but relevant now**, and **Masked, then read again**: masked tool
  results among the most relevant to the current turn, and copies the agent
  fetched again.
- **Sent twice**: near-identical chunks from different entries.
- **Offered on every request, never called**: tool definitions and what they
  cost on each request.
- **Far from the current work**: what the window carries that the current turn
  is least like.
- **Prompt order defeats caching**: the same check as `CacheOrderIssue`.

When the page runs as a claude.ai artifact, it can also ask Claude: whether the
agent's latest plan keeps to an instruction, what to name the regions, and
questions about the context answered from retrieved chunks, with citations.

## Limits

Similarity is not importance: a short constraint can matter more than a long
file it resembles nothing in. A static embedding model is much weaker than a
transformer embedder, which is why wording is mixed in; the page's slider shows
the difference. UMAP keeps neighbours together but distances between regions
mean little. The heuristics for instructions look for directive words, so they
miss instructions phrased without them.

## Toward swift-agent

The context model already records what the map needs. A native version could
add an embedder behind a protocol, a Map tab in `AgentInspector` built from
`RecordedExchange` metadata, a check after compaction for instructions the
summary dropped, masking that exempts results still close to the current turn,
and an `AgentToolProvider` that ranks definitions against the turn.

## Licences

potion-base-8M is MIT-licensed by MinishLab; see `model/LICENSE.txt`. umap-js,
from Google's PAIR team, ships under the Apache License 2.0.
