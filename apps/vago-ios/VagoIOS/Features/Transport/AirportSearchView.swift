import SwiftUI

/// 按三字码或英文名称查找机场，选择后返回上一页。
struct AirportSearchView: View {
    let onSelect: (Airport) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        List(AirportDirectory.search(query), id: \.code) { airport in
            Button {
                onSelect(airport)
                dismiss()
            } label: {
                VStack(alignment: .leading) {
                    Text("\(airport.code) · \(airport.name)")
                    Text(airport.timeZone.displayName).font(.footnote).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .overlay {
            if query.nonBlank == nil {
                ContentUnavailableView("查找机场", systemImage: "magnifyingglass", description: Text("输入三字码或英文名称，例如 SIN 或 Changi。"))
            } else if AirportDirectory.search(query).isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "三字码或英文名称")
        .autocorrectionDisabled()
        .themedScrollBackground()
        .navigationTitle("查找机场")
        .navigationBarTitleDisplayMode(.inline)
    }
}
