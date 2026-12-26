import HarmonyCore
import SwiftUI

/// The first lines of Apple Music's description of an album, fading into a MORE that opens all of it.
struct AlbumNotes: View {
    @Environment(\.appTheme) private var theme
    @Environment(\.roomyLayout) private var roomy
    let album: Album
    let html: String
    /// Whether it's next to the cover, above the play buttons, instead of below them.
    let beside: Bool
    @State private var showsAll = false
    @State private var height: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    private var lines: Int { beside && roomy ? 3 : 2 }
    private var page: Color { theme.cover ?? theme.background }

    var body: some View {
        let notes = StyledText(html: html)
        let text = Text(notes, onOneLine: true).font(.subheadline)
        let isCut = fullHeight > height + 1
        Button {
            showsAll = true
        } label: {
            text.foregroundStyle(theme.secondary).lineLimit(lines)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
                .background(alignment: .top) {
                    text.fixedSize(horizontal: false, vertical: true).hidden()
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { fullHeight = $0 }
                }
                .overlay(alignment: .bottomTrailing) {
                    // The page's colour covers the end of the last line. Masking the text would hold up scrolling.
                    if isCut {
                        HStack(spacing: 0) {
                            LinearGradient(colors: [page.opacity(0), page], startPoint: .leading, endPoint: .trailing)
                                .frame(width: 30)
                            more.hidden().frame(maxHeight: .infinity).background(page)
                        }
                        .frame(height: height / CGFloat(lines))
                        .animation(.easeOut(duration: 0.4), value: page)
                    }
                }
                .overlay(alignment: Alignment(horizontal: .trailing, vertical: .lastTextBaseline)) {
                    if isCut { more }
                }
                .multilineTextAlignment(.leading).contentShape(.rect)
        }
        // Disabling the button would dim the text.
        .buttonStyle(.plain).allowsHitTesting(isCut).accessibilityRemoveTraits(isCut ? [] : .isButton)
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
        Text("MORE").font(.footnote.weight(.semibold)).foregroundStyle(.primary)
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
