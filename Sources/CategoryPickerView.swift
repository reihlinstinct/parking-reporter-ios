import SwiftUI

/// Offline municipal subject picker. Selection by stable code only; choosing a category
/// never submits anything and never infers an offence. Port of Android CityTopicPicker.kt.
struct CategoryPickerView: View {
    let language: ReviewLanguage
    let topics: [MunicipalSubject]
    let selectedCode: String?
    let recentCodes: [String]
    let ranker: TopicRanker
    let choose: (CategoryPickerRow) -> Void
    let dismiss: () -> Void
    @State private var query = ""

    private var rows: [CategoryPickerRow] {
        CategoryPickerModel.results(query: query, topics: topics, recentCodes: recentCodes, ranker: ranker)
    }
    private var removedSelection: CategoryPickerRow? {
        guard let code = selectedCode else { return nil }
        return CategoryPickerModel.removedRow(code: code, name: nil, path: [], topics: topics)
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 12) {
                TextField(language.text("חיפוש נושא", "Search subject"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("picker-search-input")
                Text("\(rows.count) " + language.text("תוצאות", "Results"))
                    .font(.caption).foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("picker-results-count")
                if rows.isEmpty && removedSelection == nil {
                    Spacer()
                    Text(language.text("לא נמצאו נושאים תואמים", "No matching subjects"))
                        .font(.subheadline).foregroundColor(.secondary)
                        .accessibilityIdentifier("picker-empty")
                    Spacer()
                } else {
                    List {
                        if let removed = removedSelection {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(removed.displayName).font(.subheadline.weight(.semibold))
                                Text(removed.displayPath).font(.caption).foregroundColor(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(language.text("הבחירה השמורה לא נמצאת בקטלוג הנוכחי ולא הוחלפה", "The saved selection is not in the current catalog and was not replaced"))
                                    .font(.caption).foregroundColor(.orange)
                            }
                            .padding(.vertical, 6)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("picker-removed-selection")
                        }
                        ForEach(rows) { row in
                            Button { choose(row) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row.displayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(Color(uiColor: .systemBlue))
                                    // Every hierarchy path stays visible, so a repeated code remains visibly ambiguous.
                                    Text(row.displayPath)
                                        .font(.caption).foregroundColor(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .frame(minHeight: 48)
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(row.code == selectedCode ? .isSelected : [])
                            .accessibilityIdentifier("picker-row-\(row.code)")
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .navigationTitle(language.text("נושא הדיווח", "Report subject"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(language.text("סגירה", "Close")) { dismiss() } }
        }
        .navigationViewStyle(.stack)
        .environment(\.layoutDirection, language.direction)
    }
}

/// Shown when the bundled catalog cannot be verified and loaded. The picker stays closed;
/// nothing substitutes titles or guesses categories.
struct CategoryPickerUnavailableView: View {
    let language: ReviewLanguage
    let dismiss: () -> Void
    var body: some View {
        NavigationView {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "exclamationmark.triangle").font(.system(size: 42, weight: .light)).foregroundColor(.orange)
                Text(language.text("קטלוג הנושאים אינו זמין", "Subject catalog unavailable"))
                    .font(.headline)
                    .accessibilityIdentifier("picker-unavailable")
                Spacer()
            }
            .padding(24)
            .navigationTitle(language.text("נושא הדיווח", "Report subject"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(language.text("סגירה", "Close")) { dismiss() } }
        }
        .navigationViewStyle(.stack)
        .environment(\.layoutDirection, language.direction)
    }
}
