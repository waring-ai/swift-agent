# swift-agent

A provider-neutral agent loop for Swift, and SwiftUI views for chatting with its agents, presenting teams of them, and inspecting what they send.

| Product | What it is |
| --- | --- |
| `SwiftAgent` | The agent loop, tools, skills, compaction and the context model (`AgentContext`, `ContextEntry`, `ContextWindow`). |
| `SwiftAgentUI` | SwiftUI views for chatting with agents, presenting teams of them over your own canvas, and inspecting an agent's context and requests. Depends on `SwiftAgent`; apps that don't import it don't build it. |
| `SwiftAgentCodeMode` | Code Mode: an agent calls its tools from typed OCaml scripts instead of one call at a time, set per agent. Depends on `SwiftAgent`, with the `swift-agent-ocaml` runner. macOS. |

`SwiftAgent` and `SwiftAgentUI` need macOS 13 or iOS 16. `SwiftAgentCodeMode` runs scripts on macOS 13.

## Retrying a completion

Retries are off by default. Pass `retryPolicy: .transient` after `llm:` to `AgentLoop.runConversationalTurn`,
`AgentLoop.compact` or `AgentChatSession`. The policy covers each completion independently, including summaries
and delegated turns. It keeps the same request, round and metadata. Previously executed tools run only once.

```swift
let response = try await client.complete(request, connection: connection, retryPolicy: .transient)
```

The transient policy retries timeouts, lost connections, temporary connectivity failures and
`LLMError.api` statuses 408, 429, 500, 502, 503 and 504. It waits 500 ms before the first retry and 1 second
before the second. Cancellation interrupts the wait. The last error propagates when the attempts run out.

To include a provider-specific failure, pass a predicate that recognizes that error. The delay doubles after
each retry up to 30 seconds.

```swift
let policy = LLMRetryPolicy(maxRetries: 3, initialDelay: .seconds(1)) { error in
    (error as? MyProviderError)?.isTemporary == true
}
```

## SwiftAgentUI

```swift
.package(url: "<swift-agent repository URL>", branch: "main"),
// in your target:
.product(name: "SwiftAgent", package: "swift-agent"),
.product(name: "SwiftAgentUI", package: "swift-agent"),
```

### Chat with an agent

`AgentChatSession` holds one conversation and runs each turn through `AgentLoop`; `AgentChatView` is a complete
chat over it:

```swift
@StateObject private var chat = AgentChatSession(
    model: model,
    connection: connection,
    llm: client,
    provider: provider,
    agent: AgentIdentity(id: "card-42", name: "Research agent")
)

AgentChatView(session: chat, suggestions: ["What changed this week?"])
    .chatToolTitles { step in step.name == "web__search" ? "Search the web" : nil }
```

The view shows the agent's tool calls as they run, collapsed under one line between messages, and renders its
Markdown, including fenced code blocks and pipe tables. Wide tables scroll horizontally inside the message.
The view keeps the newest message in view unless the person has scrolled up to read, and then offers
a button back to it. While a turn runs, the send button stops it. A turn that fails or is stopped keeps
the prompt, with **Retry** and **Edit** under it. If its tools had already run, the conversation keeps what they did and
**Retry** carries on from there; otherwise it stays as it was. Earlier messages stay visible after
compaction, with a marker where the agent sees a summary instead. `session.context` is the conversation to save or
pass on; `reset(to:)` restores one. Pass `llm: inspector.recording(client)` to inspect the same agent live.

### Inspect tool calls

```swift
@State private var selectedToolID: ChatToolStep.ID?

AgentChatView(session: chat)
    .chatToolSelection($selectedToolID)
    .chatToolContextSizes()
```

Both options work independently on chat views and transcripts. With selection enabled, click a row to select
its step ID and use the chevron to open its details. Click empty transcript space to clear the selection.
Without a binding, clicking the row opens its details as usual. Live calls use the trace UUID string.
Saved calls use the model's call ID. The transcript clears selection when the selected step disappears.

Sizes include the tool name, compact JSON arguments and returned text. They exclude attachments and use
the current `.contextMeasure`, which defaults to estimated tokens. Pass `.chatToolContextSizes(false)` to
hide sizes again.

The completion observer and the turn's `toolCalls` include the full text in `ToolCallTrace.result`.
Use `resultSummary` for a short preview or for older traces without a result. Encoded traces now include
the full text, so consider what your host logs or stores. Images and files stay on the tool message.

### Chat context and custom turns

The header shows how full the agent's context is until its next compaction (see
[Context usage](#context-usage)). Without a header, it shows under the composer.

To call the loop yourself, for a budget or a custom provider, give the session a `turn` closure and pass its
observer through:

```swift
AgentChatSession(context: saved, agent: identity) { context, prompt, observer in
    try await AgentLoop.runConversationalTurn(context: context, userContent: prompt, model: model,
                                              connection: connection, llm: client, provider: provider,
                                              observer: observer, agent: identity)
}
```

Turns report their context usage through the same observer. Pass the session the `compaction` they use as well, to show
it for a restored conversation before its first turn.

The pieces are public for hosts that build their own layout:

| View or type | What it is |
| --- | --- |
| `ChatTranscript` | A scrolling chat of `ChatTimelineItem`s that follows the newest, with a footer slot. `ChatTranscript(context:)` shows any conversation, read-only. |
| `ChatTimelineItem` | A conversation as a person reads it: messages, tool calls with their outcomes, summaries and host notices. |
| `ChatMessageBubble` | One message with Markdown, tables, code blocks and attachments. |
| `ChatToolActivity` / `ChatToolStep` | A run of tool calls as one line that opens into each call's input and output. |
| `ChatComposer` | A growing message field with attachments and a send or stop button. |
| `AgentChatHeader` / `AgentAvatar` | An agent's avatar, name, status and context usage, with a slot for your own controls. |
| `ContextUsageGauge` | How full a context is until its next compaction, as a ring and percentage or a wide bar. |
| `ChatAttachmentView` / `ChatAttachmentChip` | An image thumbnail, or a chip naming a file. |
| `ChatTypingIndicator` | Dots for an agent that is working on a reply. |

### Present agents over your own canvas

Apps that run several agents tend to put something big in the middle, such as a graph, a document or a map, and
float the agents over it. `FloatingPanelLayout` does the floating: a canvas that fills the space, panels over its
leading and trailing edges and a bar along the bottom:

```swift
@StateObject private var replay = ConversationReplay()
@State private var showsTeam = true
@State private var selected: String?

FloatingPanelLayout(
    isShowingLeading: $showsTeam,
    isShowingTrailing: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })
) {
    AgentTeamMap(agents: team, selection: $selected)   // or your own canvas
} leading: {
    AgentRoster(agents: team, selection: $selected)
} trailing: {
    if let agent = team.first(where: { $0.id == selected }) {
        AgentConversationPanel(agent: agent, entries: replay.entries(for: agent.id),
                               agents: team, selection: $selected)
    }
} bottom: {
    ReplayBar(replay: replay)
}
```

`team` is an `[AgentPresence]`: each agent's identity, what it is doing (`AgentActivity`), a detail such as its
model, and its `contextUsage`, which the roster, the map and the conversation panel show. Agents with a `parentID` are drawn under that agent. After each turn, call
`replay.record(result.context, for: agent)`. Only entries it hasn't seen become new steps, so the replay follows every
agent live. A person can pause it while the agents keep working, step back through what each one did, or play it
forward, and every transcript shows its conversation as it was at that step.

The canvas is never resized. It reads `floatingPanelInsets` from the environment to keep its content clear of the
panels, as `AgentTeamMap` does. Panels stay alive while hidden, so a draft or a scroll position survives closing one.
Each panel gets a `dismissFloatingPanel` action, and headers inside one, including `AgentChatView`'s, show a close
button. In a narrow window the leading panel narrows first, and a cramped bar spans the width under the panels.

To talk to one agent over the whole app, put a chat overlay on the window's root view. It drops from the top centre:

```swift
@State private var isAsking = false

ContentView()
    .agentChatOverlay(isPresented: $isAsking, session: session, suggestions: ["What changed today?"])
    .toolbar {
        Button("Ask Agent") { isAsking.toggle() }
            .keyboardShortcut("k")
    }
```

The composer takes focus as the chat shows. The header's close button, a click outside and Escape close it, except
that Escape stops the agent while it works. Like the panels, the chat stays alive while closed, so the draft survives.
`floatingModal` is the same overlay for any content; views inside it read `isFloatingModalPresented`.

| View or type | What it is |
| --- | --- |
| `FloatingPanelLayout` | A full-size canvas with floating leading and trailing panels and a bottom bar. |
| `floatingSurface(cornerRadius:)` / `FloatingCaption` | The floating look (Liquid Glass on macOS 26 and iOS 26, a material before that), and a capsule label for a corner of the canvas. |
| `AgentPresence` / `AgentActivity` | An agent, what it is doing, and the words and colours every agent view uses for it. |
| `AgentRoster` | Agents in a list, indented under the agent they report to, with their status. |
| `AgentTeamMap` | Agents as a tree on a canvas, showing who is working, kept clear of the panels. |
| `AgentConversationPanel` | One agent's conversation to read, with its status and a menu to switch agent. |
| `agentChatOverlay(isPresented:session:…)` | A chat with one agent in a modal that drops from the top centre of the window. |
| `floatingModal(isPresented:width:height:content:)` | Any view in a floating modal that drops from the top centre, over a dimmed backdrop. |
| `ConversationReplay` / `ReplayBar` | Every agent's steps in order, with a position to pause, scrub, step or play from, and the controls for it. |

### Inspect a context you already hold

`AgentTurnResult.context`, or any `AgentContext` you keep, can be shown as it is:

```swift
import SwiftAgentUI

AgentInspector(context: result.context)
```

### Inspect agents live

Wrap your LLM client so every request an agent makes, compaction included, is recorded:

```swift
@StateObject private var inspector = AgentInspectorStore()

let result = try await AgentLoop.runConversationalTurn(
    context: context,
    userPrompt: prompt,
    model: model,
    connection: connection,
    llm: inspector.recording(client),
    provider: provider,
    agent: AgentIdentity(id: "card-42", name: "Research agent")
)

// Anywhere in your UI:
LiveAgentInspector(store: inspector)
```

Recording passes each request through unchanged. It keeps the request and its response, never the `LLMSnapshot` it was sent over, so API keys aren't stored.

### The forms

`AgentInspector` switches between these. Each is public on its own, for hosts that want just one:

| View | Shows |
| --- | --- |
| `ContextOverview` | How full the context is until its next compaction, size of prompt and conversation, a breakdown by kind, the largest sections and entries, what compaction folded away, and sections whose stability order defeats prompt caching. |
| `PromptSectionsView` / `ContextSectionDetail` | Each prompt section with its parameter values highlighted where they landed, its template and version, and parameters the template never uses. |
| `ConversationTranscript` / `ContextEntryRow` | The conversation turn by turn, including entries folded into summaries, with tool calls, results and attachments. Filter by kind or text. |
| `RequestsView` / `RequestInspector` | Each request: agent, turn, round and purpose; what filled it; every message with the entry it stands for and the original of any it sent rewritten; tools offered; the response, usage and cost. |
| `InspectorJSONView` | Any `Encodable` value, such as the context, as pretty-printed JSON. |
| `ContextBreakdownBar` | A `ContextBreakdown` as a proportional bar with a legend. |

### Gallery

`SwiftAgentGallery` is a macOS app for reviewing the chat views and the inspector against mocked conversations:

```sh
swift run SwiftAgentGallery
```

Or open `Package.swift` in Xcode and run the `SwiftAgentGallery` scheme. Each scenario runs through the real `AgentLoop`
against a scripted model (`ScriptedLLMClient`), so the conversations and requests it shows are the loop's own: tool
rounds, parallel reads, tool errors, image results, skills, templated prompts, attachments, each compaction strategy, endpoint
failures and several agents sharing one store. **Chat** shows one agent's conversation as a person sees it, and
**Inspector** shows it in the inspector; **Replay** runs the scenario slowly into the live inspector. The **Chat
playground** is an interactive `AgentChatView` over a pretend model, with the live inspector beside it on demand.
The **Team workspace** runs the coordinator scenario slowly in a `FloatingPanelLayout`, with the roster, the selected
agent's conversation and the replay bar floating over a team map. The **Chat overlay** page shows
`agentChatOverlay` on the gallery window: ⌘K opens a chat with the demo agent from the top centre over any page. **Export…** saves a conversation as JSON, and **Open Context…** (⌘O) opens an
encoded `AgentContext` or an array of chat messages.

To add a scenario, write it in the matching file under `Sources/SwiftAgentGallery/Scenarios` and list it in
`GalleryCatalogue`. `GalleryScenarioTests` fails if a script runs out of replies or a turn fails unexpectedly.

### Measuring

Sizes are estimated tokens (UTF-8 bytes / 4) by default. Pick another unit, or your model's ratio, for a whole subtree:

```swift
AgentInspector(context: context)
    .contextMeasure(.estimatedTokens(bytesPerToken: 3.6))
```

`ContextBreakdown(context:measure:)` and `ContextBreakdown(request:measure:)` give the same figures without UI.

### Context usage

`ContextUsage` says how full a context is as a percentage of the way to its next compaction. The compaction strategy
measures it against its own trigger, so 100% always means that compaction is due:

| Strategy | What fills up |
| --- | --- |
| `archive`, `selfManaged` | Estimated message tokens against the automatic `tokenThreshold`, excluding meter and ID labels. |
| `llmSummary`, `hybrid` | Tool-calling rounds since the last summary, or prompt tokens against `tokenThreshold` when that is nearer. |
| `none`, `searchableHistory`, `observationMasking` | Nothing: they have no point at which they compact, so there is no percentage and the views leave it out. |

```swift
let observer = AgentLoopObserver(onContextUsage: { await model.show($0) })   // as a turn runs
let usage = compaction.contextUsage(of: context)                            // for a context you hold

ContextUsageGauge(usage, style: .bar)
AgentPresence(identity, activity: .idle, contextUsage: usage)
```

Every turn request also carries it as `metadata.contextUsage`, which is where `LiveAgentInspector` reads it. A custom
`AgentContextCompactor` has no percentage until it implements `contextUsage(of:lastPromptTokens:)`; one that wraps
another strategy forwards the call.

### Archive compaction (the default)

`AgentCompactionStrategy.archive()` is the default for `AgentLoop` and `AgentChatSession`. It sends the whole
conversation until the messages reach about 250,000 estimated tokens (UTF-8 bytes / 4; the system prompt and tool
definitions don't count). Then it replaces old tool results with pointers in one batch:

```text
[Archived read_record result, call c12, 8231 characters. Read it with read_context_history {"id": "c12"}. It starts: …]
```

The latest three tool-calling rounds stay whole, and so does any result the agent hasn't replied after yet, until the
conversation is half as large again as the threshold. A batch only goes when it frees at least half the conversation,
because rewriting earlier messages costs the provider's prompt cache. Which results are archived is worked out from
the messages alone, so every later request repeats the same pointers until the next batch. Results with images or
files stay whole.

When pointers alone no longer keep the conversation under the threshold, the turn's own model summarizes all but the
last three rounds within the conversation, so the provider serves the history from its prompt cache. The summary keeps
the call IDs of archived results that still matter.

Archive offers `search_context_history` (one `query` or several `terms`) and `read_context_history` (by entry number or
tool call `id`) from the first request. Both tools read the full `AgentContext.entries`, including history the host
preloaded outside the active conversation. Compaction keeps the tool definitions and their order stable for prompt
caching. Once results are archived or history is summarized, the system prompt reminds the agent to check the
originals, which remain in the context.

```swift
compaction: AgentCompactionStrategy.archive(tokenThreshold: 120_000, tailTurns: 5)
```

### Self-managed compaction (opt-in)

```swift
compaction: AgentCompactionStrategy.selfManaged()
```

This enables model-directed archiving on top of `archive`. The model can retire a build log as soon as it has
the diagnosis, even within the most recent three tool rounds. The same automatic archive and summary fallback
still applies. Set `tokenThreshold`, `tailTurns` and `summarizerModel` as for `archive`.

The loop offers `archive_context`, `read_context_history` and `search_context_history` from the first request.
Eligible results show an archive ID and estimated savings. A model can select several at once with
`archive_context {"ids":["call_1","call_3"]}`. The next request replaces those results with pointers.
An unknown or ambiguous ID fails the whole batch. Attachments, skill loads and results shorter than their
pointers cannot be selected. To recover an original, call `read_context_history {"id":"call_1"}`.

After a tool round the model sees the estimated message size against the automatic threshold, elapsed time,
and turn usage and cost when available. The threshold excludes system prompts and tool schemas. Choose it
with headroom for the model's context window. Earlier meter readings stay fixed for prompt caching.

Save the returned `AgentContext` to retain the original results, selections and readings across sessions.
Selections also replay from plain message history while the corresponding results and archive calls remain
active. The original conversation stays available to history tools after a summary when using `AgentContext`.

Try **Self-managed context** in the Gallery to inspect an archive and a later read. Each edit can invalidate
the cached prompt from the first selected result onward, so compare billed cost as well as tokens.

### Searchable history compaction

Pass `compaction: AgentCompactionStrategy.searchableHistory(tailTurns: 3)` to
`AgentLoop.runConversationalTurn`. Each request carries the latest three user
turns, including all tool rounds since the latest user message. The minimum
window is one user turn. No summarization request is needed.

The model can call `search_context_history` for case-insensitive literal matches
and `read_context_history` to page through an entry. Both tools use only the
conversation supplied to this turn. They search message text, tool names,
arguments, results, and attachment metadata. The context retains attachments
in their original form.

Keep a separate `AgentContext` for each agent conversation. Pass the returned
`context` into the next turn, or encode and restore it to resume after a restart.
Calling `AgentLoop.compact(context:...)` explicitly marks older entries inactive
while keeping them searchable. For plain-message callers, `canonicalMessages`
retains the transcript and `requestMessages` contains the recent window.

### When a turn fails

`runConversationalTurn` throws when the endpoint fails, a budget runs out or the turn is cancelled, and a throwing turn
returns no context. Keep the latest `onContextUpdate` so that the agent remembers what its tools already did, and run a
turn with an empty `userContent` to carry on from it:

```swift
let observer = AgentLoopObserver(onContextUpdate: { await store.save($0) })   // after each round of tool calls

// After a failure:
let result = try await AgentLoop.runConversationalTurn(context: await store.latest, userContent: [], /* … */)
```

A tool call the turn was cancelled during is answered with an `ERROR` result saying that it may have taken effect.
`AgentChatSession` does all of this for its **Retry**.

The loop handles these itself:

| What happens | What the turn does |
| --- | --- |
| The output limit cuts a reply off (`finish_reason` is `length` or `max_tokens`) | Asks the model to go on, up to 3 times. `reply` is the whole text. |
| A reply has neither text nor tool calls | Asks again, up to 2 times. If it is still empty, throws `emptyResponse`, or returns the empty reply when tools ran. |
| An in-conversation summary request is answered with tool calls | Refuses the calls without running them and asks once more. |
| Compaction fails, or its summary is empty, cut off or still tool calls | Goes on with the history it had, reports `onCompactionFailure`, and tries again after 5 rounds. |

`AgentLoop.compact`, which a host calls itself, still throws when the summary request fails.

### Delegating to helpers

Pass an `AgentDelegation` and the agent gets a `delegate` tool, which gives separate tasks to helpers that work at the
same time and returns their reports once all are done:

```swift
try await AgentLoop.runConversationalTurn(context: context, userPrompt: prompt, model: model,
                                          connection: connection, llm: client, provider: provider,
                                          delegation: AgentDelegation(maxTasks: 4, maxRounds: 40))
```

A helper starts with an empty conversation and the agent's own prompt, tools and skills. It can't delegate further, and
gets only the tools marked `isReadOnly` unless its task says `can_edit`. The loop answers the tool itself, in place of
any `delegate` tool the provider has. `AgentDelegation` also sets:

- `model` and `compaction`, where helpers should differ from the agent
- `guidance` in the agent's prompt, and `helperGuidance` in each helper's
- `helperProvider`, for helpers that need a provider with state of their own
- `onTranscript`, to keep a helper's whole conversation, which is otherwise dropped

Helpers belong to the turn. Their spend reaches `onSpend` and the result's `spend`, and a spent budget or cancelling the
turn stops them. One that runs out of rounds is asked for what it has; one that fails says so in its report and the others
go on. `onDelegation` reports what they do as they do it.

The conversation keeps a `DelegatedRun` for each helper on the result's entry (`ContextEntry.delegation`): its task,
outcome, number of tool calls, time, spend and report. It is never sent to the model. The chat shows the helpers while
they work, and opens each into its tool calls and report; after the turn, only the number of tool calls is kept.
`AgentChatSession` takes a `delegation` too.

### Images and files from tools

A tool returns text from `call`. To return an image or a file as well, implement `callResult` and return an
`AgentToolResult`; answer `call` with the result's text for callers that read only text:

```swift
struct ScreenshotTool: AgentTool {
    let id = "screenshot"
    var definitions: [AgentToolDefinition] { [/* … */] }

    func callResult(name: String, arguments: JSONValue) async throws -> AgentToolResult {
        .image(try await capturePNG(), mimeType: "image/png", caption: "The window as it is now.")
    }

    func call(name: String, arguments: JSONValue) async throws -> String {
        try await callResult(name: name, arguments: arguments).text
    }
}
```

`StaticAgentToolProvider` passes results through. A provider of your own does the same by implementing
`executeResult`; without it, the loop gets `execute`'s text. The loop sends a result as the tool message's content
parts, an image as `image_url`, which suits a backend that maps tool results to a provider that takes images in
them. OpenAI's Chat Completions takes only text in a tool message, so a backend for it sends
`request.messages.movingToolAttachmentsToUserMessages()`, which moves each round's images and files into a user
message after its results. Observation masking replaces an older result's images along with its text.

## SwiftAgentCodeMode

Code Mode gives an agent four tools in place of, or beside, its own: `search_tools`, `describe_tools`, `run_ocaml` and
`inspect_run`. The agent finds the tools it needs, reads their typed OCaml signatures, and runs one script that chains
the calls, filters and joins what they return, and prints only the answer. The whole script type-checks before any tool
is called. Tools with an `outputSchema` give the script OCaml records rather than JSON.

Wrap each agent's provider in its own `CodeModeToolProvider`, so each agent has its own settings and its own runs:

```swift
.product(name: "SwiftAgentCodeMode", package: "swift-agent"),

let researcher = CodeModeToolProvider(
    base: StaticAgentToolProvider(systemPrompt: prompt, tools: tools),
    configuration: CodeModeConfiguration(
        exposure: .replacing(except: ["read_file"]),   // scriptable tools move behind run_ocaml; read_file stays direct
        scriptable: .sources(["github", "memory"])     // what scripts may call; everything else stays a direct tool
    )
)
let reviewer = CodeModeToolProvider(base: reviewerTools, configuration: .off)   // calls its tools directly

await researcher.engine.update { $0.limits.defaultSeconds = 30 }   // applies from the agent's next step
let runs = await researcher.engine.runs                            // what its scripts did, newest first
```

| Setting | What it does |
| --- | --- |
| `exposure` | `.off`; `.alongside` keeps every direct tool and adds Code Mode's; `.replacing(except:)` hides the tools scripts can call, except those named. |
| `scriptable` | Which tools scripts may call: `.all`, `.none`, `.named`, `.sources` (the `source__` prefix or the definition's `source`) or `.matching`. |
| `names` | Code Mode's tool names, with an optional prefix such as `portal__`. |
| `limits` | Script size, default and longest timeout, concurrent and batched calls, memory, concurrent runs and runs kept. |
| `offersSkill` | Whether the agent is offered the `code-mode` skill that teaches the workflow. |

Scripts call the base provider's `executeResult`, so local tools and tools from other services (such as Agent Portal's,
through `PortalToolProvider`) can be called from the same script. A tool result starting with `ERROR` reaches the
script as `Portal.Tool_error`. Images and files that tools return go back with the run's summary. Tools are grouped
into one OCaml module per source (`github__search_issues` is `Github.search_issues`). Tools without a `source__`
prefix are grouped by their definition's `source`, or else into `Tools`.

Each script runs in a fresh `swift-agent-ocaml` process, which is killed at its deadline, past its memory limit or when
the turn is cancelled. Inside it, scripts reach only Stdlib, Yojson and the tool bridge: no files, network or processes.
`ProcessCodeRunner.bundled()` finds the runner beside the app's executable, in `Contents/Library/Helpers` or
`Contents/MacOS`, or in SwiftPM's build products. An app embeds the `swift-agent-ocaml` product there. Without a
runner, Code Mode stays off and the agent keeps its direct tools. In chat views, a `run_ocaml` call shows the script's
first line and opens into the whole script. CodeMode/README.md covers the OCaml toplevel.
