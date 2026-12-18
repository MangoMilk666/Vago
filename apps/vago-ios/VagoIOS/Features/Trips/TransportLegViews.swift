import SwiftUI

/// 行程详情中的“交通”一栏：列出飞行和火车，可以增加、修改和删除。已结束的行程也可以补录。
struct TransportSection: View {
    let tripUuid: String
    @EnvironmentObject private var tripContext: TripContextStore
    @State private var editedLeg: TransportLeg?
    @State private var isCreatorPresented = false
    @State private var errorMessage = ""

    var body: some View {
        Section("交通") {
            ForEach(tripContext.transportLegs(tripUuid: tripUuid)) { leg in
                Button { editedLeg = leg } label: { TransportLegRow(leg: leg) }
                    .buttonStyle(.plain)
                    .accessibilityHint("编辑这段交通行程")
            }
            .onDelete(perform: delete)
            Button("添加飞行或火车", systemImage: "plus") { isCreatorPresented = true }
            if !errorMessage.isEmpty {
                Text(errorMessage).font(.footnote).foregroundStyle(.red)
            }
        }
        .sheet(item: $editedLeg) { TransportLegForm(tripUuid: tripUuid, leg: $0) }
        .sheet(isPresented: $isCreatorPresented) { TransportLegForm(tripUuid: tripUuid, leg: nil) }
    }

    private func delete(_ offsets: IndexSet) {
        let legs = tripContext.transportLegs(tripUuid: tripUuid)
        do {
            for index in offsets { try tripContext.deleteLeg(uuid: legs[index].uuid) }
            errorMessage = ""
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct TransportLegRow: View {
    let leg: TransportLeg

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: leg.mode.symbol).frame(width: 24).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(leg.departurePlace) → \(leg.arrivalPlace)")
                Text("\(timeText(leg.departureAt, zone: leg.departureZone)) 出发")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("\(timeText(leg.arrivalAt, zone: leg.arrivalZone)) 到达")
                    .font(.footnote).foregroundStyle(.secondary)
                if !details.isEmpty {
                    Text(details).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        let price = leg.price.flatMap { price in leg.currency.map { "\($0) \(price)" } }
        return [leg.serviceNumber, leg.carrier, leg.cabinClass, leg.seatNumber, leg.aircraftType, price]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// 出发和到达都显示当地时间。
    private func timeText(_ date: Date, zone: TimeZone) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone))
    }
}

struct TransportLegForm: View {
    /// 一端的地点和时间。wallTime 把当地时间的年月日时分当作 GMT 保存，更换时区时用户看到的时间不变。
    struct Endpoint {
        var place = ""
        var wallTime: Date
        var zone: TimeZone
        var latitude = ""
        var longitude = ""

        var date: Date {
            // 先用近似时刻取得时差，再用算出的时刻核对一次，夏令时切换当天也能得到正确结果。
            let approximate = wallTime.addingTimeInterval(-TimeInterval(zone.secondsFromGMT(for: wallTime)))
            return wallTime.addingTimeInterval(-TimeInterval(zone.secondsFromGMT(for: approximate)))
        }

        init(now: Date) {
            zone = .current
            let wall = now.addingTimeInterval(TimeInterval(TimeZone.current.secondsFromGMT(for: now)))
            // 去掉秒，与选择器的精度一致。
            wallTime = Date(timeIntervalSince1970: (wall.timeIntervalSince1970 / 60).rounded(.down) * 60)
        }

        /// 填入已保存的一端。savedZone 只有固定时差，不知道当地何时切换夏令时。
        init(mode: TransportMode, place: String, date: Date, savedZone: TimeZone, latitude: Double?, longitude: Double?) {
            self.place = place
            // 如果机场当时的时差与保存的相同，改用机场时区，用户修改日期后时差会随夏令时变化。
            // 如果不同，说明时差是用户或文件另外指定的，保持不变。
            if mode == .flight, let airport = AirportDirectory.airport(place),
               airport.timeZone.offsetMinutes(at: date) == savedZone.offsetMinutes(at: date) {
                zone = airport.timeZone
            } else {
                zone = savedZone
            }
            wallTime = date.addingTimeInterval(TimeInterval(zone.secondsFromGMT(for: date)))
            self.latitude = latitude.map { String($0) } ?? ""
            self.longitude = longitude.map { String($0) } ?? ""
        }
    }

    let leg: TransportLeg?
    // 如果指定了方式，不显示方式选择。
    let fixedMode: TransportMode?
    let onSave: (TransportLeg) -> Void
    @EnvironmentObject private var tripContext: TripContextStore
    @Environment(\.dismiss) private var dismiss
    // 用户选择的所属行程；为 nil 时按出发日期推荐。
    @State private var chosenTrip: TransportTripChoice?
    // 用户输入的新行程名称；为 nil 时使用出发地和目的地。
    @State private var newTripTitle: String?
    // 保存失败后重试时仍使用同一个编号。
    @State private var newTripUuid = StableIdentifier.hex(UUID())
    @State private var mode: TransportMode
    @State private var departure: Endpoint
    @State private var arrival: Endpoint
    @State private var carrier: String
    @State private var serviceNumber: String
    @State private var cabinClass: String
    @State private var seatNumber: String
    @State private var seatType: String
    @State private var aircraftType: String
    @State private var price: String
    @State private var currency: String
    @State private var notes: String
    @State private var errorMessage = ""

    /// tripUuid 为 nil 时，所属行程按出发日期推荐。
    init(
        tripUuid: String?, leg: TransportLeg?, fixedMode: TransportMode? = nil,
        onSave: @escaping (TransportLeg) -> Void = { _ in }
    ) {
        self.leg = leg
        self.fixedMode = fixedMode
        self.onSave = onSave
        _chosenTrip = State(initialValue: tripUuid.map { .existing($0) })
        _mode = State(initialValue: leg?.mode ?? fixedMode ?? .flight)
        let now = Date()
        _departure = State(initialValue: leg.map {
            Endpoint(
                mode: $0.mode, place: $0.departurePlace, date: $0.departureAt, savedZone: $0.departureZone,
                latitude: $0.departureLatitude, longitude: $0.departureLongitude
            )
        } ?? Endpoint(now: now))
        _arrival = State(initialValue: leg.map {
            Endpoint(
                mode: $0.mode, place: $0.arrivalPlace, date: $0.arrivalAt, savedZone: $0.arrivalZone,
                latitude: $0.arrivalLatitude, longitude: $0.arrivalLongitude
            )
        } ?? Endpoint(now: now.addingTimeInterval(2 * 60 * 60)))
        _carrier = State(initialValue: leg?.carrier ?? "")
        _serviceNumber = State(initialValue: leg?.serviceNumber ?? "")
        _cabinClass = State(initialValue: leg?.cabinClass ?? "")
        _seatNumber = State(initialValue: leg?.seatNumber ?? "")
        _seatType = State(initialValue: leg?.seatType ?? "")
        _aircraftType = State(initialValue: leg?.aircraftType ?? "")
        _price = State(initialValue: leg?.price ?? "")
        _currency = State(initialValue: leg?.currency ?? "CNY")
        _notes = State(initialValue: leg?.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                if fixedMode == nil {
                    Picker("方式", selection: $mode) {
                        ForEach(TransportMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                endpointSection("出发", $departure)
                endpointSection("到达", $arrival)
                tripSection
                Section("班次") {
                    TextField(mode == .flight ? "航班号（可选）" : "车次（可选）", text: $serviceNumber)
                        .textInputAutocapitalization(.characters)
                    TextField(mode == .flight ? "航空公司（可选）" : "铁路公司（可选）", text: $carrier)
                    TextField(mode == .flight ? "舱位（可选）" : "席别（可选）", text: $cabinClass)
                    TextField("座位号（可选）", text: $seatNumber)
                    TextField("座位位置，例如靠窗（可选）", text: $seatType)
                    if mode == .flight { TextField("机型（可选）", text: $aircraftType) }
                }
                Section("票价") {
                    TextField("金额（可选）", text: $price).keyboardType(.decimalPad)
                    if price.nonBlank != nil { CurrencyPicker(title: "币种", selection: $currency) }
                }
                Section("备注") {
                    TextField("备注（可选）", text: $notes, axis: .vertical).lineLimit(2...6)
                }
                if let message = problem ?? errorMessage.nonBlank {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
            }
            .autocorrectionDisabled()
            .themedScrollBackground()
            .navigationTitle((leg == nil ? "添加" : "编辑") + formSubject)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存", action: save).disabled(!hasPlaces || tripChoice == nil || problem != nil)
                }
            }
        }
    }

    private var formSubject: String {
        switch fixedMode {
        case .flight: "航班"
        case .train: "火车行程"
        case nil: "交通行程"
        }
    }

    // MARK: - 所属行程

    private var departureDay: Date { CalendarDay.day(containing: departure.date, in: departure.zone) }
    private var arrivalDay: Date { CalendarDay.day(containing: arrival.date, in: arrival.zone) }

    /// 用户选择的行程；没有选择时按出发日期推荐。已在网页端删除的行程不能上传，不推荐。
    private var tripChoice: TransportTripChoice? {
        chosenTrip ?? .suggestion(
            trips: tripContext.trips.filter { !tripContext.removedOnServerUuids.contains($0.uuid) },
            departureDay: departureDay
        )
    }

    private var tripTitle: String {
        newTripTitle ?? "\(placeName(departure).nonBlank ?? "出发地") → \(placeName(arrival).nonBlank ?? "目的地")"
    }

    /// 要保存的地点名称；已知机场使用机场表中的大写三字码。
    private func placeName(_ endpoint: Endpoint) -> String {
        let name = endpoint.place.trimmingCharacters(in: .whitespacesAndNewlines)
        return mode == .flight ? AirportDirectory.airport(name)?.code ?? name : name
    }

    private var tripSection: some View {
        Section {
            Picker("所属行程", selection: Binding { tripChoice } set: { chosenTrip = $0 }) {
                // 多份行程包含出发日期时没有推荐，由用户选择。
                if tripChoice == nil { Text("请选择").tag(TransportTripChoice?.none) }
                Text("新建行程").tag(TransportTripChoice?.some(.new))
                ForEach(tripContext.trips) { trip in
                    Text(tripLabel(trip)).tag(TransportTripChoice?.some(.existing(trip.uuid)))
                }
            }
            .pickerStyle(.navigationLink)
            if tripChoice == .new {
                TextField("行程名称", text: Binding { tripTitle } set: { newTripTitle = $0 })
            }
        } footer: {
            switch tripChoice {
            case nil:
                Text("有多份行程包含出发日期，请选择一份。")
            case .new:
                Text("将新建行程，日期为 \(CalendarDay.displayText(min(departureDay, arrivalDay))) 至 \(CalendarDay.displayText(max(departureDay, arrivalDay)))。")
            case .existing:
                EmptyView()
            }
        }
    }

    private func tripLabel(_ trip: Trip) -> String {
        let dates = "\(CalendarDay.displayText(trip.startDate)) 至 \(CalendarDay.displayText(trip.endDate))"
        let note = tripContext.removedOnServerUuids.contains(trip.uuid) ? "，已在网页端删除，只保存在本机" : ""
        return "\(trip.title)（\(dates)\(note)）"
    }

    private func endpointSection(_ title: String, _ endpoint: Binding<Endpoint>) -> some View {
        let airport = mode == .flight ? AirportDirectory.airport(endpoint.wrappedValue.place) : nil
        return Section {
            TextField(mode == .flight ? "机场三字码，例如 PVG" : "车站名称", text: endpoint.place)
                .textInputAutocapitalization(mode == .flight ? .characters : .never)
                .onChange(of: airport?.code) { _, _ in
                    // 如果填写了已知机场，时区随机场改变。
                    if let airport { endpoint.wrappedValue.zone = airport.timeZone }
                }
            if mode == .flight {
                NavigationLink("查找机场") {
                    AirportSearchView { endpoint.wrappedValue.place = $0.code }
                }
            } else {
                NavigationLink("查找车站") {
                    StationSearchView(stations: RecordedStation.list(from: tripContext.transportLegs)) { station in
                        endpoint.wrappedValue.place = station.name
                        // 记录过的车站没有坐标时，保留表单中原来的坐标。
                        if let latitude = station.latitude, let longitude = station.longitude {
                            endpoint.wrappedValue.latitude = String(latitude)
                            endpoint.wrappedValue.longitude = String(longitude)
                        }
                        // 当地时间保持不变，只换时区。
                        switch station.zone {
                        case .region(let zone):
                            endpoint.wrappedValue.zone = zone
                        case .recorded(let recorded):
                            endpoint.wrappedValue.zone = recorded.zone(keeping: endpoint.wrappedValue.zone)
                        case nil:
                            break
                        }
                    }
                }
            }
            DatePicker("当地时间", selection: endpoint.wallTime)
                .environment(\.timeZone, .gmt)
            NavigationLink {
                TimeZoneList(selection: endpoint.zone)
            } label: {
                LabeledContent("时区", value: endpoint.wrappedValue.zone.displayName)
            }
            if mode == .train {
                TextField("纬度（可选）", text: endpoint.latitude).keyboardType(.numbersAndPunctuation)
                TextField("经度（可选）", text: endpoint.longitude).keyboardType(.numbersAndPunctuation)
            }
        } header: {
            Text(title)
        } footer: {
            if let airport {
                Text(airport.name)
            } else if mode == .flight, endpoint.wrappedValue.place.nonBlank != nil {
                Text("机场表中没有这个三字码，请选择时区；地图上不会画出这段航线。")
            } else if mode == .train {
                Text("坐标可以用“查找车站”填入，也可以手动填写。填写两端坐标后，“火车”页面的地球才会画出这段路线，行程地图在没有 GPS 记录时也会画出。")
            }
        }
    }

    private var hasPlaces: Bool { departure.place.nonBlank != nil && arrival.place.nonBlank != nil }

    /// 与服务端的限制一致，避免保存到本机后无法上传。
    private var problem: String? {
        let texts = [
            ("地点", departure.place, 200), ("地点", arrival.place, 200), ("承运公司", carrier, 100),
            ("班次", serviceNumber, 32), ("舱位或席别", cabinClass, 32), ("座位号", seatNumber, 16),
            ("座位位置", seatType, 32), ("机型", aircraftType, 64), ("备注", notes, 2000),
        ]
        if let tooLong = texts.first(where: { $0.1.unicodeScalars.count > $0.2 }) {
            return "\(tooLong.0)不能超过 \(tooLong.2) 个字"
        }
        if tripChoice == .new, hasPlaces {
            if tripTitle.nonBlank == nil { return "请填写行程名称" }
            if tripTitle.unicodeScalars.count > 100 { return "行程名称不能超过 100 个字" }
        }
        if arrival.date <= departure.date { return "到达时间必须晚于出发时间" }
        if let price = price.nonBlank, !TransferLimit.isAmount(price) { return "票价请只填写数字，最多两位小数" }
        if mode == .train, !Self.isCoordinateValid(departure) || !Self.isCoordinateValid(arrival) {
            return "经度和纬度必须同时填写，并且在有效范围内"
        }
        return nil
    }

    /// 判断坐标是否没有填写，或者两项都正确。
    private static func isCoordinateValid(_ endpoint: Endpoint) -> Bool {
        guard endpoint.latitude.nonBlank != nil || endpoint.longitude.nonBlank != nil else { return true }
        guard let latitude = Double(endpoint.latitude), let longitude = Double(endpoint.longitude) else { return false }
        return TransferLimit.latitude.contains(latitude) && TransferLimit.longitude.contains(longitude)
    }

    private func save() {
        func place(_ endpoint: Endpoint) -> (name: String, latitude: Double?, longitude: Double?) {
            let name = placeName(endpoint)
            guard mode == .flight else { return (name, Double(endpoint.latitude), Double(endpoint.longitude)) }
            let airport = AirportDirectory.airport(name)
            return (name, airport?.latitude, airport?.longitude)
        }
        let from = place(departure)
        let to = place(arrival)
        let tripUuid: String
        let newTrip: Trip?
        switch tripChoice {
        case let .existing(uuid):
            tripUuid = uuid
            newTrip = nil
        case .new:
            tripUuid = newTripUuid
            newTrip = TransportTripChoice.newTrip(
                uuid: newTripUuid, title: tripTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                departureDay: departureDay, arrivalDay: arrivalDay,
                today: CalendarDay.day(containing: Date(), in: .current)
            )
        case nil:
            return
        }
        do {
            let saved = TransportLeg(
                uuid: leg?.uuid ?? StableIdentifier.hex(UUID()), tripUuid: tripUuid, mode: mode,
                carrier: carrier.nonBlank, serviceNumber: serviceNumber.nonBlank,
                departurePlace: from.name, departureLatitude: from.latitude, departureLongitude: from.longitude,
                departureAt: departure.date,
                departureUtcOffsetMinutes: departure.zone.offsetMinutes(at: departure.date),
                arrivalPlace: to.name, arrivalLatitude: to.latitude, arrivalLongitude: to.longitude,
                arrivalAt: arrival.date, arrivalUtcOffsetMinutes: arrival.zone.offsetMinutes(at: arrival.date),
                cabinClass: cabinClass.nonBlank, seatNumber: seatNumber.nonBlank, seatType: seatType.nonBlank,
                aircraftType: mode == .flight ? aircraftType.nonBlank : nil,
                price: price.nonBlank, currency: price.nonBlank == nil ? nil : currency,
                notes: notes.nonBlank, dataSource: leg?.dataSource ?? DataSource.vago,
                importBatchUuid: leg?.importBatchUuid
            )
            try tripContext.saveLeg(saved, creating: newTrip)
            onSave(saved)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
