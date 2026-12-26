import HarmonyCore
import SwiftUI

/// The first lines of Apple Music's description of an album, fading into a MORE that opens all of it.
struct AlbumNotes: View {
    @Environment(\.roomyLayout) private var roomy
    let album: Album
    let html: String
    /// Whether it's next to the cover, where it's smaller, instead of below the play buttons.
    let beside: Bool
    @State private var showsAll = false
    @State private var height: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var lines: Int { beside && roomy ? 3 : 2 }

    var body: some View {
        let notes = StyledText(html: html)
        let text = Text(notes, onOneLine: true).font(beside ? .subheadline : .body)
        let isCut = fullHeight > height + 1
        Button {
            showsAll = true
        } label: {
            text.foregroundStyle(.primary.opacity(0.68)).lineLimit(lines)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
                .background(alignment: .top) {
                    text.fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { fullHeight = $0 }
                }
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        if isCut {
                            HStack(spacing: 0) {
                                Color.black
                                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 30)
                                more.hidden()
                            }.frame(height: height / CGFloat(lines))
                        }
                    }
                }
                .overlay(alignment: Alignment(horizontal: .trailing, vertical: .lastTextBaseline)) {
                    if isCut { more }
                }
                .multilineTextAlignment(.leading).contentShape(.rect)
        }
        .buttonStyle(.plain).disabled(!isCut)
        .accessibilityLabel(notes.plain).accessibilityHint(isCut ? "Shows the whole description" : "")
        // Spaced like Apple Music's.
        .padding(beside ? .init() : EdgeInsets(top: 2, leading: 0, bottom: -5, trailing: 0))
        .padding(.top, beside && roomy ? 20 : 0)
        .transition(.opacity)
        .sheet(isPresented: $showsAll) {
            AlbumNotesSheet(album: album, notes: notes)
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
    }

    private var more: some View {
        Text("MORE").font((beside ? Font.footnote : .subheadline).weight(.semibold)).foregroundStyle(.primary)
            .fixedSize()
    }
}

private struct AlbumNotesSheet: View {
    @Environment(\.appTheme) private var theme
    let album: Album
    let notes: StyledText

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(album.name).font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                    Text([album.artistName, album.year.map(String.init)].compactMap(\.self).joined(separator: " · "))
                        .foregroundStyle(theme.secondary)
                }
                Text(notes).font(.body).lineSpacing(5).textSelection(.enabled)
                Text("From Apple Music").font(.footnote).foregroundStyle(theme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24).padding(.top, 28).padding(.bottom, 24)
            .frame(maxWidth: 640).frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .scrollEdgeEffectStyle(.soft, for: .all)
    }
}

extension Text {
    fileprivate init(_ styled: StyledText, onOneLine: Bool = false) {
        var result = AttributedString()
        for run in styled.runs {
            var part = AttributedString(
                onOneLine
                    ? run.text.replacingOccurrences(of: #"\s*\n\s*"#, with: " ", options: .regularExpression) : run.text
            )
            var intent = InlinePresentationIntent()
            if run.bold { intent.insert(.stronglyEmphasized) }
            if run.italic { intent.insert(.emphasized) }
            if !intent.isEmpty { part.inlinePresentationIntent = intent }
            result += part
        }
        self.init(result)
    }
}
