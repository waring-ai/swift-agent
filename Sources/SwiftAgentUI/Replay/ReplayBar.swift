//
//  ReplayBar.swift
//  SwiftAgentUI
//
//  Controls for a conversation replay: step, play, scrub and go back to
//  live, with what the shown step did and room for the host's controls.
//  Floats along the bottom of a canvas, or sits under a transcript.
//

import SwiftUI

/// Pause a `ConversationReplay`, step or scrub through it, play it at a speed, and go back to following it live.
public struct ReplayBar<Accessory: View>: View {
    @ObservedObject private var replay: ConversationReplay
    private let accessory: Accessory

    public init(replay: ConversationReplay, @ViewBuilder accessory: () -> Accessory) {
        self.replay = replay
        self.accessory = accessory()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            transport
            HStack(spacing: 8) {
                if replay.isLive && replay.isReceiving {
                    liveBadge
                }
                // One line, so the bar keeps its height as steps go by.
                Text(caption)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(caption)
                    .frame(maxWidth: .infinity, alignment: .leading)
                accessory
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .floatingSurface(cornerRadius: 14)
    }

    // MARK: - Parts

    private var transport: some View {
        HStack(spacing: 10) {
            Button {
                replay.stepBack()
            } label: {
                Label("Step Back", systemImage: "backward.frame.fill")
            }
            .disabled(replay.position == 0)
            .help("Pause and step back one step")
            playButton
            Button {
                replay.step()
            } label: {
                Label("Step Forward", systemImage: "forward.frame.fill")
            }
            .disabled(replay.isLive)
            .help("Step forward one step")
            Slider(value: position, in: 0...Double(max(replay.steps.count, 1)), step: 1)
                .disabled(replay.steps.isEmpty)
                .accessibilityLabel("Position")
            Text("\(replay.position) / \(replay.steps.count)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
            if !replay.isLive {
                Picker("Speed", selection: $replay.speed) {
                    ForEach(ConversationReplay.speeds, id: \.self) { speed in
                        Text("\(Int(speed))×").tag(speed)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Playback speed")
                Button {
                    replay.goLive()
                } label: {
                    Label("Go to Latest", systemImage: "forward.end.fill")
                }
                .help(replay.isReceiving ? "Follow the agents as they work" : "Show the latest step")
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private var playButton: some View {
        if replay.isLive {
            Button {
                replay.pause()
            } label: {
                Label("Pause", systemImage: "pause.fill")
            }
            .disabled(replay.steps.isEmpty)
            .help(replay.isReceiving ? "Pause the view here. The agents keep working." : "Pause here")
        } else {
            Button {
                replay.togglePlaying()
            } label: {
                Label(replay.isPlaying ? "Pause" : "Play", systemImage: replay.isPlaying ? "pause.fill" : "play.fill")
            }
            .help(replay.isPlaying ? "Pause" : "Play forward from here")
        }
    }

    private var liveBadge: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(.green)
                .frame(width: 6, height: 6)
            Text("Live")
                .fontWeight(.medium)
        }
        .foregroundStyle(.green)
    }

    // MARK: - Helpers

    private var caption: String {
        if let current = replay.current {
            return current.summary
        }
        return replay.steps.isEmpty ? "Steps appear here as the agents work." : "Before the first step"
    }

    private var position: Binding<Double> {
        Binding {
            Double(replay.position)
        } set: { value in
            replay.seek(to: Int(value.rounded()))
        }
    }
}

extension ReplayBar where Accessory == EmptyView {
    public init(replay: ConversationReplay) {
        self.init(replay: replay) { EmptyView() }
    }
}

// MARK: - Previews

#Preview("Replay bar") {
    ReplayBar(replay: ConversationReplay(context: InspectorSamples.context, agent: InspectorSamples.agent)) {
        Button("Run Again") {}
    }
    .padding()
    .frame(width: 720)
}
