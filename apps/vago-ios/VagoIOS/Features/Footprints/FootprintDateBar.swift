import SwiftUI
import UIKit

/// 地图底部的日期控件：全部、前一天、日期、后一天、今天。
struct FootprintDateBar: View {
    @ObservedObject var repository: FootprintRepository
    // 历史行程不包含今天时不显示“今天”。
    let showsToday: Bool
    @State private var isCalendarPresented = false

    private var isShowingAll: Bool { repository.selection == .all }

    var body: some View {
        HStack(spacing: 4) {
            selectionButton("全部", isSelected: isShowingAll) { repository.select(.all) }
                .accessibilityHint("显示整份行程的定位点，不连线")
            Divider().frame(height: 20)
            stepButton("前一个有足迹的日期", symbol: "chevron.left", day: repository.previousDay)
            Button {
                // 如果正在显示全部，先回到上次查看的日期；否则打开日历。
                if isShowingAll {
                    repository.select(.day(repository.lastDay))
                } else {
                    isCalendarPresented = true
                }
            } label: {
                Text(Self.title(of: repository.lastDay, today: repository.today))
                    .font(.subheadline.weight(isShowingAll ? .regular : .semibold))
                    .foregroundStyle(isShowingAll ? .secondary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(minWidth: 96, minHeight: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityHint(isShowingAll ? "显示这一天" : "打开日历")
            stepButton("后一个有足迹的日期", symbol: "chevron.right", day: repository.nextDay)
            if showsToday {
                Divider().frame(height: 20)
                selectionButton("今天", isSelected: repository.selection == .day(repository.today)) {
                    repository.select(.day(repository.today))
                }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .sheet(isPresented: $isCalendarPresented) {
            FootprintCalendarSheet(days: repository.days, selectedDay: repository.lastDay) { day in
                repository.select(.day(day))
                isCalendarPresented = false
            }
        }
    }

    private func selectionButton(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(minWidth: 44, minHeight: 36)
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func stepButton(_ label: String, symbol: String, day: Date?) -> some View {
        Button {
            if let day { repository.select(.day(day)) }
        } label: {
            Image(systemName: symbol)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .disabled(day == nil)
        .opacity(day == nil ? 0.3 : 1)
        .accessibilityLabel(label)
    }

    /// 例如“12月1日 周二”；不是今年时加上年份。
    static func title(of day: Date, today: Date, locale: Locale = Locale(identifier: "zh_CN")) -> String {
        // 行程日期固定按 GMT 保存，显示时也要使用 GMT。
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let isThisYear = calendar.component(.year, from: day) == calendar.component(.year, from: today)
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt)
        let date = day.formatted(isThisYear ? style.month().day() : style.year().month().day())
        return "\(date) \(day.formatted(style.weekday(.abbreviated)))"
    }
}

/// 日历：有足迹的日期带圆点，只有这些日期可以选择。
private struct FootprintCalendarSheet: View {
    let days: [Date]
    let selectedDay: Date
    let onSelect: (Date) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FootprintCalendarView(days: days, selectedDay: selectedDay, onSelect: onSelect)
                .padding(.horizontal)
                .frame(maxHeight: .infinity, alignment: .top)
                .navigationTitle("选择日期")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                }
        }
        .presentationDetents([.height(500), .large])
    }
}

/// 系统日历控件，SwiftUI 的 DatePicker 不能给日期加标记。
private struct FootprintCalendarView: UIViewRepresentable {
    let days: [Date]
    let selectedDay: Date
    let onSelect: (Date) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICalendarView {
        let view = UICalendarView()
        var calendar = Calendar(identifier: .gregorian)
        // 日期与时区无关，统一用 GMT 换算，避免相差一天。
        calendar.timeZone = .gmt
        view.calendar = calendar
        view.timeZone = .gmt
        view.locale = Locale(identifier: "zh_CN")
        view.delegate = context.coordinator
        if let first = days.first, let last = days.last {
            // 可选范围必须包含当前日期，否则系统会报错；今天没有足迹时它可能在范围之外。
            view.availableDateRange = DateInterval(start: min(first, selectedDay), end: max(last, selectedDay))
        }
        let selection = UICalendarSelectionSingleDate(delegate: context.coordinator)
        let components = Coordinator.components(of: selectedDay)
        selection.setSelected(components, animated: false)
        view.selectionBehavior = selection
        view.setVisibleDateComponents(components, animated: false)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UICalendarView, context: Context) {
        let oldDays = context.coordinator.parent.days
        context.coordinator.parent = self
        // 如果日历打开期间出现了新的日期，补上标记。
        let changed = Set(oldDays).symmetricDifference(days)
        if !changed.isEmpty {
            view.reloadDecorations(forDateComponents: changed.map(Coordinator.components(of:)), animated: false)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UICalendarViewDelegate, UICalendarSelectionSingleDateDelegate {
        var parent: FootprintCalendarView { didSet { daySet = Set(parent.days) } }
        private var daySet: Set<Date>

        init(_ parent: FootprintCalendarView) {
            self.parent = parent
            daySet = Set(parent.days)
        }

        private static let calendar: Calendar = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            return calendar
        }()

        static func components(of day: Date) -> DateComponents {
            var components = calendar.dateComponents([.year, .month, .day], from: day)
            components.calendar = calendar
            return components
        }

        private static func day(of components: DateComponents) -> Date? {
            calendar.date(from: DateComponents(
                year: components.year, month: components.month, day: components.day
            ))
        }

        func calendarView(
            _ calendarView: UICalendarView, decorationFor dateComponents: DateComponents
        ) -> UICalendarView.Decoration? {
            guard let day = Self.day(of: dateComponents), daySet.contains(day) else { return nil }
            return .default(color: calendarView.tintColor, size: .small)
        }

        func dateSelection(
            _ selection: UICalendarSelectionSingleDate, canSelectDate dateComponents: DateComponents?
        ) -> Bool {
            guard let dateComponents, let day = Self.day(of: dateComponents) else { return false }
            return daySet.contains(day)
        }

        func dateSelection(
            _ selection: UICalendarSelectionSingleDate, didSelectDate dateComponents: DateComponents?
        ) {
            guard let dateComponents, let day = Self.day(of: dateComponents) else { return }
            parent.onSelect(day)
        }
    }
}
