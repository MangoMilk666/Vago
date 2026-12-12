import SwiftUI

/// 机票样式的航班卡片。点击后在地球上显示这段航线。
struct FlightTicketCard: View {
    let flight: TransportLeg
    let isSelected: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    // 票面固定为浅色，文字固定为深色，不随深浅模式变化。
    private let paper = Color(red: 0.97, green: 0.95, blue: 0.88)
    private let ink = Color(red: 0.10, green: 0.10, blue: 0.12)
    private let faintInk = Color(red: 0.38, green: 0.37, blue: 0.35)

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 0) {
                band
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 14) {
                        endpoints
                        DashedLine(isVertical: false).frame(height: 1)
                        stubItems
                    }
                    .padding(14)
                } else {
                    HStack(spacing: 0) {
                        endpoints.padding(14)
                        DashedLine(isVertical: true).frame(width: 1)
                        VStack(spacing: 8) { stubItems }.padding(.vertical, 12).frame(width: 96)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(ink)
            .background(paper)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay {
                let shape = RoundedRectangle(cornerRadius: 14)
                if isSelected {
                    shape.strokeBorder(theme.routeColor(step: 1, of: 2, for: colorScheme), lineWidth: 3)
                } else if colorScheme == .light {
                    // 日间面板是白色，用细边框分开浅色票面。
                    shape.strokeBorder(.black.opacity(0.12), lineWidth: 1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("在地球上显示这段航线")
        .accessibilityAction(named: "编辑", onEdit)
        .accessibilityAction(named: "删除", onDelete)
        // 菜单放在按钮之外，点击它不会触发选中。
        .overlay(alignment: .topTrailing) {
            Menu {
                Button("编辑", systemImage: "pencil", action: onEdit)
                Button("删除", systemImage: "trash", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis").foregroundStyle(.white).frame(width: 44, height: 40)
            }
            // 图标不随辅助功能字号放大，避免盖住日期。
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            // 旁白使用上面的“编辑”“删除”操作。
            .accessibilityHidden(true)
        }
    }

    private var band: some View {
        let date = Text(CalendarDay.displayText(flight.departureDay)).lineLimit(1).minimumScaleFactor(0.5)
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading) {
                    date
                    if let carrier = flight.carrier { Text(carrier).lineLimit(1) }
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack {
                    Text(flight.carrier ?? "").lineLimit(1)
                    Spacer(minLength: 8)
                    date
                }
            }
        }
        .font(.footnote.monospaced().weight(.medium))
        .foregroundStyle(.white)
        .padding(.leading, 14)
        .padding(.trailing, 46)
        .frame(minHeight: 40)
        .background(theme.accent)
    }

    private var endpoints: some View {
        // 如果使用辅助功能字号，两端上下排列，否则时间会超出卡片。
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return VStack(alignment: .leading, spacing: 10) {
            layout {
                endpoint("出发", flight.departurePlace, time(flight.departureAt, flight.departureZone), "", .leading)
                endpoint(
                    "到达", flight.arrivalPlace, time(flight.arrivalAt, flight.arrivalZone), dayOffsetText,
                    typeSize.isAccessibilitySize ? .leading : .trailing
                )
            }
            if flight.departureCoordinate == nil || flight.arrivalCoordinate == nil {
                Text("缺少机场坐标，地球上不显示").font(.caption2).foregroundStyle(faintInk)
            }
        }
    }

    private func endpoint(
        _ title: String, _ code: String, _ time: String, _ dayOffset: String, _ alignment: HorizontalAlignment
    ) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            Text(title).font(.caption2).foregroundStyle(faintInk)
            Text(code).font(.largeTitle.monospaced()).lineLimit(1).minimumScaleFactor(0.5)
            Text(AirportDirectory.airport(code)?.name ?? " ")
                .font(.caption2.monospaced()).foregroundStyle(faintInk).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(time).font(.callout.monospaced())
                Text(dayOffset).font(.caption2.monospaced())
            }
            .fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .top))
    }

    @ViewBuilder
    private var stubItems: some View {
        stubItem("航班", flight.serviceNumber)
        stubItem("座位", flight.seatNumber)
        stubItem("机型", flight.aircraftType)
    }

    private func stubItem(_ title: String, _ value: String?) -> some View {
        VStack(alignment: typeSize.isAccessibilitySize ? .leading : .center, spacing: 1) {
            Text(title).font(.caption2).foregroundStyle(faintInk)
            Text(value ?? "-").font(.footnote.monospaced()).lineLimit(1).minimumScaleFactor(0.6)
        }
    }

    /// 当地时间，固定使用 24 小时制。
    private func time(_ date: Date, _ zone: TimeZone) -> String {
        date.formatted(Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            timeZone: zone, calendar: Calendar(identifier: .gregorian)
        ))
    }

    /// 到达日期与出发日期不同时显示，例如 +1。
    private var dayOffsetText: String {
        let offset = flight.arrivalDayOffset
        return offset == 0 ? "" : offset > 0 ? "+\(offset)" : "\(offset)"
    }

    private var accessibilityText: String {
        var parts = [
            "\(CalendarDay.displayText(flight.departureDay))，\(flight.departurePlace) 飞往 \(flight.arrivalPlace)",
            "当地时间 \(time(flight.departureAt, flight.departureZone)) 出发",
            "当地时间 \(time(flight.arrivalAt, flight.arrivalZone)) 到达",
        ]
        if flight.arrivalDayOffset != 0 { parts.append("到达日期 \(CalendarDay.displayText(flight.arrivalDay))") }
        if let number = flight.serviceNumber { parts.append("航班 \(number)") }
        if let seat = flight.seatNumber { parts.append("座位 \(seat)") }
        return parts.joined(separator: "，")
    }
}

private struct DashedLine: View {
    let isVertical: Bool

    var body: some View {
        GeometryReader { geometry in
            Path { path in
                path.move(to: .zero)
                path.addLine(to: isVertical
                    ? CGPoint(x: 0, y: geometry.size.height) : CGPoint(x: geometry.size.width, y: 0))
            }
            .stroke(.black.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        }
    }
}
