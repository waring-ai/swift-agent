# swift-agent

A provider-neutral agent loop for Swift, and SwiftUI views for chatting with its agents and inspecting what they send.

| Product | What it is |
| --- | --- |
| `SwiftAgent` | The agent loop, tools, skills, compaction and the context model (`AgentContext`, `ContextEntry`, `ContextWindow`). |
| `SwiftAgentUI` | SwiftUI views for chatting with agents, and for inspecting an agent's context and requests. Depends on `SwiftAgent`; apps that don't import it don't build it. |

Both need macOS 13 or iOS 16.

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
Markdown and code blocks. While a turn runs, the send button stops it. A turn that fails or is stopped leaves the
conversation as it was and keeps the prompt, with **Retry** and **Edit** under it. Earlier messages stay visible after
compaction, with a marker where the agent sees a summary instead. `session.context` is the conversation to save or
pass on; `reset(to:)` restores one. Pass `llm: inspector.recording(client)` to inspect the same agent live.

To call the loop yourself, for a budget or a custom provider, give the session a `turn` closure and pass its
observer through:

```swift
AgentChatSession(context: saved, agent: identity) { context, prompt, observer in
    try await AgentLoop.runConversationalTurn(context: context, userContent: prompt, model: model,
                                              connection: connection, llm: client, provider: provider,
                                              observer: observer, agent: identity)
}
```

The pieces are public for hosts that build their own layout:

| View or type | What it is |
| --- | --- |
| `ChatTranscript` | A scrolling chat of `ChatTimelineItem`s that follows the newest, with a footer slot. `ChatTranscript(context:)` shows any conversation, read-only. |
| `ChatTimelineItem` | A conversation as a person reads it: messages, tool calls with their outcomes, summaries and host notices. |
| `ChatMessageBubble` | One message, with Markdown, code blocks and attachments. |
| `ChatToolActivity` / `ChatToolStep` | A run of tool calls as one line that opens into each call's input and output. |
| `ChatComposer` | A growing message field with attachments and a send or stop button. |
| `AgentChatHeader` / `AgentAvatar` | An agent's avatar, name and status, with a slot for your own controls. |
| `ChatAttachmentView` / `ChatAttachmentChip` | An image thumbnail, or a chip naming a file. |
| `ChatTypingIndicator` | Dots for an agent that is working on a reply. |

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
| `ContextOverview` | Size of prompt and conversation, a breakdown by kind, the largest sections and entries, what compaction folded away, and sections whose stability order defeats prompt caching. |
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
rounds, parallel reads, tool errors, skills, templated prompts, attachments, each compaction strategy, endpoint
failures and several agents sharing one store. **Chat** shows one agent's conversation as a person sees it, and
**Inspector** shows it in the inspector; **Replay** runs the scenario slowly into the live inspector. The **Chat
playground** is an interactive `AgentChatView` over a pretend model, with the live inspector beside it on demand. **Export…** saves a conversation as JSON, and **Open Context…** (⌘O) opens an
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
