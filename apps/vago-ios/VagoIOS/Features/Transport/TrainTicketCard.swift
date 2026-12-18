import SwiftUI

/// 车票样式的火车行程卡片。点击后在地球上显示这段路线。
struct TrainTicketCard: View {
    let train: TransportLeg
    let isSelected: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    // 票面固定为白色，文字固定为深色，不随深浅模式变化。
    private let paper = Color.white
    private let ink = Color(red: 0.10, green: 0.10, blue: 0.12)
    private let faintInk = Color(red: 0.42, green: 0.42, blue: 0.45)

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 10) {
                Text("火车票")
                    .font(.footnote)
                    .foregroundStyle(faintInk)
                    .frame(maxWidth: .infinity)
                    // 右上角留给菜单按钮。
                    .padding(.horizontal, 40)
                stations
                Text(timeLine).font(.callout.monospacedDigit())
                bottomLine
                if train.departureCoordinate == nil || train.arrivalCoordinate == nil {
                    Text("缺少车站坐标，地球上不显示").font(.caption2).foregroundStyle(faintInk)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .foregroundStyle(ink)
            .background(paper)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay {
                let shape = RoundedRectangle(cornerRadius: 16)
                if isSelected {
                    shape.strokeBorder(theme.routeColor(step: 1, of: 2, for: colorScheme), lineWidth: 3)
                } else if colorScheme == .light {
                    // 日间面板是白色，用细边框分开白色票面。
                    shape.strokeBorder(.black.opacity(0.12), lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("在地球上显示这段路线")
        .accessibilityAction(named: "编辑", onEdit)
        .accessibilityAction(named: "删除", onDelete)
        // 菜单放在按钮之外，点击它不会触发选中。
        .overlay(alignment: .topTrailing) {
            Menu {
                Button("编辑", systemImage: "pencil", action: onEdit)
                Button("删除", systemImage: "trash", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(faintInk).frame(width: 44, height: 40)
            }
            // 图标不随辅助功能字号放大，避免盖住内容。
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            // 旁白使用上面的“编辑”“删除”操作。
            .accessibilityHidden(true)
        }
    }

    /// 出发站在左，到达站在右，中间是箭头。站名最多两行，过长时缩小字号。
    @ViewBuilder
    private var stations: some View {
        let arrow = Image(systemName: "arrow.right").font(.title3.weight(.semibold)).foregroundStyle(theme.accent)
        if typeSize.isAccessibilitySize {
            // 辅助功能字号下左右放不下，改为上下排列。
            VStack(alignment: .leading, spacing: 4) {
                stationName(train.departurePlace, alignment: .leading)
                arrow.rotationEffect(.degrees(90))
                stationName(train.arrivalPlace, alignment: .leading)
            }
        } else {
            HStack(alignment: .center, spacing: 12) {
                stationName(train.departurePlace, alignment: .leading)
                arrow
                stationName(train.arrivalPlace, alignment: .trailing)
            }
        }
    }

    private func stationName(_ name: String, alignment: TextAlignment) -> some View {
        Text(name)
            .font(.title2.bold())
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .multilineTextAlignment(alignment)
            .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
    }

    /// 例如“12月15日 10:00 开 13:00 到”，跨零点到达时在到达时间后标注“+1”。
    private var timeLine: String {
        let date = train.departureAt.formatted(Date.VerbatimFormatStyle(
            format: "\(month: .defaultDigits)月\(day: .defaultDigits)日",
            timeZone: train.departureZone, calendar: Calendar(identifier: .gregorian)
        ))
        let departure = TransportText.time(train.departureAt, train.departureZone)
        let arrival = TransportText.time(train.arrivalAt, train.arrivalZone) + TransportText.dayOffset(train)
        return "\(date)  \(departure) 开  \(arrival) 到"
    }

    /// 左侧是铁路公司和车次，右侧是席别和座位；没有填写的显示“--”。
    private var bottomLine: some View {
        let service = [train.carrier, train.serviceNumber].compactMap { $0 }.joined(separator: " ")
        let seat = "\(train.cabinClass ?? "--")  \(train.seatNumber ?? "--")"
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .lastTextBaseline, spacing: 12))
        return layout {
            Text(service.isEmpty ? "--" : service)
                .font(.title3.weight(.medium))
                .foregroundStyle(theme.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            Text(seat).font(.footnote).lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    private var accessibilityText: String {
        var parts = [
            "\(CalendarDay.displayText(train.departureDay))，\(train.departurePlace) 开往 \(train.arrivalPlace)",
            "当地时间 \(TransportText.time(train.departureAt, train.departureZone)) 出发",
            "当地时间 \(TransportText.time(train.arrivalAt, train.arrivalZone)) 到达",
        ]
        if train.arrivalDayOffset != 0 { parts.append("到达日期 \(CalendarDay.displayText(train.arrivalDay))") }
        if let carrier = train.carrier { parts.append(carrier) }
        if let number = train.serviceNumber { parts.append("车次 \(number)") }
        if let cabin = train.cabinClass { parts.append(cabin) }
        if let seat = train.seatNumber { parts.append("座位 \(seat)") }
        return parts.joined(separator: "，")
    }
}
