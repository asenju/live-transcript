import SwiftUI
import TranscriptCore

/// Keep example content out of the meeting model, connected sources and saved history.
struct OfflineAnswerExample: View {
    @State private var selected: String?
    @State private var result: LiveNoteMatch?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Try an offline example").fontWeight(.semibold)
                Spacer()
                Button(selected == nil ? "Try it" : "Close example") {
                    if selected == nil { show(SourceOnboarding.questions[0]) }
                    else { selected = nil; result = nil }
                }
            }
            if let selected {
                VStack(alignment: .leading, spacing: 8) {
                    Text(selected).fontWeight(.medium).foregroundStyle(Theme.onMarker)
                        .padding(.horizontal, 4).padding(.vertical, 2).background(Theme.marker)
                    if let source = result?.source, let line = source.line {
                        Text(source.text).font(.serif(23)).fixedSize(horizontal: false, vertical: true)
                        Text("\(source.title), line \(line) · Fictional notes").font(.caption).foregroundStyle(Theme.soft)
                    } else {
                        Text("No answer found in the example notes.").foregroundStyle(Theme.soft)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14).onStage().clipShape(RoundedRectangle(cornerRadius: 8))
                Button("Try another question") {
                    if let next = SourceOnboarding.questions.first(where: { $0 != selected }) { show(next) }
                }.buttonStyle(.link)
            } else {
                Text("Use fictional notes without recording, signing in or saving a meeting.")
                    .font(.callout).foregroundStyle(Theme.soft)
            }
        }.padding(.vertical, 6)
    }

    private func show(_ question: String) {
        result = SourceOnboarding.sampleAnswer(to: question)
        selected = question
    }
}
