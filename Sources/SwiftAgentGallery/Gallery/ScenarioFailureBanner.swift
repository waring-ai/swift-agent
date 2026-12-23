//
//  ScenarioFailureBanner.swift
//  SwiftAgentGallery
//

import SwiftUI

/// The steps of a run that threw, and why.
struct ScenarioFailureBanner: View {
    let failures: [ScenarioRun.Failure]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(failures) { failure in
                Label {
                    Text("Step \(failure.step + 1), \(failure.agent.name): ").bold() + Text(failure.message)
                } icon: {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .foregroundStyle(.red)
                }
                .font(.callout)
                .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}

// MARK: - Previews

#Preview("Failure banner") {
    ScenarioFailureBanner(failures: [
        ScenarioRun.Failure(
            step: 0,
            agent: GalleryFixtures.researcher,
            message: "LLM error 429: Rate limit reached for frontier-large. Retry after 20s."
        ),
        ScenarioRun.Failure(
            step: 1,
            agent: GalleryFixtures.researcher,
            message: "Expected 'choices' in the response body."
        )
    ])
    .frame(width: 800)
    .padding(.top, 12)
}
