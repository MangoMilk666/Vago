import SwiftUI

extension TimeZone {
    /// 例如“中国标准时间（GMT+8）”。
    var displayName: String {
        let offset = localizedName(for: .shortStandard, locale: Locale(identifier: "en_US")) ?? identifier
        guard let name = localizedName(for: .standard, locale: Locale(identifier: "zh_Hans")), name != offset else {
            return offset
        }
        return name
    }

    fileprivate var offsetText: String {
        let minutes = offsetMinutes(at: Date())
        return String(format: "GMT%@%02d:%02d", minutes < 0 ? "-" : "+", abs(minutes) / 60, abs(minutes) % 60)
    }
}

/// 可搜索的时区列表，选择后返回上一页。
struct TimeZoneList: View {
    @Binding var selection: TimeZone
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private static let zones = TimeZone.knownTimeZoneIdentifiers.compactMap(TimeZone.init(identifier:))

    private var results: [TimeZone] {
        guard let query = query.nonBlank else { return Self.zones }
        return Self.zones.filter {
            $0.identifier.replacingOccurrences(of: "_", with: " ").localizedCaseInsensitiveContains(query)
                || $0.displayName.localizedCaseInsensitiveContains(query)
                || $0.offsetText.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List(results, id: \.identifier) { zone in
            Button {
                selection = zone
                dismiss()
            } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(zone.identifier.replacingOccurrences(of: "_", with: " "))
                        Text("\(zone.displayName) · \(zone.offsetText)").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if zone.identifier == selection.identifier { Image(systemName: "checkmark") }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .searchable(text: $query, prompt: "城市或时差，例如 Singapore")
        .themedScrollBackground()
        .navigationTitle("选择时区")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct CurrencyPicker: View {
    let title: String
    @Binding var selection: String

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(Locale.commonISOCurrencyCodes, id: \.self) { code in
                Text("\(code) \(Locale(identifier: "zh_Hans").localizedString(forCurrencyCode: code) ?? "")").tag(code)
            }
        }
        .pickerStyle(.navigationLink)
    }
}
