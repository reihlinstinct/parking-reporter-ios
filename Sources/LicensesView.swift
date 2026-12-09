import SwiftUI

/// Offline licenses and data-source notices screen, linked from Settings
/// (issue #91). All text is bundled; links open externally only on tap.
struct LicensesView: View {
    let language: ReviewLanguage
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(language.text(
                    "ייחוסים ורישיונות של מקורות המידע והרכיבים הכלולים בגרסה זו.",
                    "Attributions and licenses for the data sources and components shipped in this version."
                )).font(.footnote).foregroundColor(.secondary)
                ForEach(DataNotices.all(language), id: \.id) { notice in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(notice.title).font(.headline)
                        Text(notice.body).font(.footnote).foregroundColor(.secondary)
                        ForEach(notice.links, id: \.self) { link in
                            Button {
                                if let url = URL(string: link) { openURL(url) }
                            } label: {
                                Text(link)
                                    .font(.footnote)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .foregroundColor(AppTheme.accent)
                            .environment(\.layoutDirection, .leftToRight)
                            .accessibilityLabel(link)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                }
            }.padding()
        }
        .navigationTitle(language.text("רישיונות ומקורות מידע", "Licenses and data sources"))
        .navigationBarTitleDisplayMode(.inline)
        .environment(\.layoutDirection, language.direction)
    }
}
