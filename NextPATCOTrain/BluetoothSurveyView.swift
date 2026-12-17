#if PATCO_BLUETOOTH_ENABLED
import Combine
import CoreBluetooth
import Network
import SwiftUI
import UIKit

// This observer never connects to peripherals or supplies evidence to trip tracking.
@MainActor
final class BluetoothSurvey: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate {
    static let captureLimit = 250_000
    @Published private(set) var scanning = false
    @Published private(set) var requested = false
    @Published private(set) var status = "Not scanning"
    @Published private(set) var eventCount = 0
    @Published private(set) var recent: [String] = []
    @Published private(set) var error: String?
    @Published private(set) var cellularStatus = "Not monitoring"
    @Published private(set) var networkStatus = "Not monitoring"
    @Published private(set) var devices: [String: SurveyDeviceSnapshot] = [:]
    @Published private(set) var networkSnapshots: [String: SurveyNetworkSnapshot] = [:]
    @Published var excludePhonesAndTablets = true
    @Published var excludeAccessories = true
    private var central: CBCentralManager?
    private var networkMonitors: [NWPathMonitor] = []
    private var bluetoothRequested = false
    private var sessionID = UUID().uuidString
    private var lastSamples: [UUID: Date] = [:]
    private let encoder = JSONEncoder()
    let fileURL: URL

    override init() {
        fileURL = URL.applicationSupportDirectory.appendingPathComponent("bluetooth-survey.jsonl")
        super.init()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? Data(contentsOf: fileURL) {
            eventCount = data.split(separator: 10).count
        }
    }

    func start(includeBluetooth: Bool = true) {
        guard BluetoothReleaseAvailability.isEnabled else { return }
        guard !requested, eventCount < Self.captureLimit else { return }
        error = nil
        sessionID = UUID().uuidString
        lastSamples.removeAll()
        devices.removeAll()
        networkSnapshots.removeAll()
        requested = true
        bluetoothRequested = includeBluetooth
        status = includeBluetooth ? "Waiting for Bluetooth" : "Bluetooth disabled for survey"
        record("surveyRequested", fields: [
            "appVersion": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            "appBuild": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
            "osVersion": ProcessInfo.processInfo.operatingSystemVersionString,
            "sampling": "At most one advertisement per device per 2 seconds; foreground only",
            "scope": "Network path availability and optional Core Bluetooth advertisements; no cellular signal strength or tower IDs",
            "bluetoothEnabled": String(includeBluetooth),
            "excludeLikelyPhonesAndTablets": String(excludePhonesAndTablets),
            "excludeLikelyAudioAndInputAccessories": String(excludeAccessories),
            "deviceFilter": "Advertised-name heuristic; unknown devices retained; previously recorded events unchanged"
        ])
        guard requested else { return }
        startNetworkMonitoring()
        guard includeBluetooth else { return }
        guard CBCentralManager.authorization == .allowedAlways else {
            status = "Enable trip tracking to grant Bluetooth access for station detection"
            return
        }
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main,
                                       options: [CBCentralManagerOptionShowPowerAlertKey: false])
        } else {
            updateState()
        }
    }

    func stop(reason: String = "Stopped by user") {
        guard requested || scanning else { return }
        central?.stopScan()
        stopNetworkMonitoring()
        bluetoothRequested = false
        scanning = false
        requested = false
        status = reason
        record("surveyStopped", fields: ["reason": reason])
    }

    func clear() {
        stop()
        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                try FileManager.default.removeItem(at: fileURL)
            }
            eventCount = 0
            recent = []
            lastSamples = [:]
            devices = [:]
            networkSnapshots = [:]
            status = "Not scanning"
            error = nil
        } catch { self.error = "Could not clear survey: \(error.localizedDescription)" }
    }

    func mark(station: Station, event: String) {
        guard requested else { return }
        record("stationMarker", fields: ["stationID": station.id, "stationName": station.name,
                                          "event": event, "source": "manual"])
        recent.insert("\(Date().formatted(date: .omitted, time: .standard)) - \(event): \(station.name)", at: 0)
        recent = Array(recent.prefix(8))
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) { updateState() }

    private func startNetworkMonitoring() {
        cellularStatus = "Waiting for network update"
        networkStatus = "Waiting for network update"
        let generation = sessionID
        for (scope, monitor) in [("default", NWPathMonitor()),
                                  ("cellular", NWPathMonitor(requiredInterfaceType: .cellular))] {
            monitor.pathUpdateHandler = { [weak self] path in
                let observedAt = Date()
                let state: String
                switch path.status {
                case .satisfied: state = "available"
                case .unsatisfied: state = "unavailable"
                case .requiresConnection: state = "requiresConnection"
                @unknown default: state = "unknown"
                }
                let interfaces: [(NWInterface.InterfaceType, String)] = [
                    (.cellular, "cellular"), (.wifi, "wifi"), (.wiredEthernet, "ethernet"),
                    (.loopback, "loopback"), (.other, "other")
                ]
                var fields = [
                    "scope": scope, "pathStatus": state,
                    "usesInterfaces": interfaces.filter { path.usesInterfaceType($0.0) }.map(\.1).joined(separator: ","),
                    "availableInterfaceTypes": interfaces.filter { kind, _ in path.availableInterfaces.contains { $0.type == kind } }.map(\.1).joined(separator: ","),
                    "isExpensive": String(path.isExpensive), "isConstrained": String(path.isConstrained),
                    "supportsDNS": String(path.supportsDNS), "supportsIPv4": String(path.supportsIPv4),
                    "supportsIPv6": String(path.supportsIPv6)
                ]
                if path.status == .unsatisfied {
                    switch path.unsatisfiedReason {
                    case .notAvailable: fields["unsatisfiedReason"] = "notAvailable"
                    case .cellularDenied: fields["unsatisfiedReason"] = "cellularDenied"
                    case .wifiDenied: fields["unsatisfiedReason"] = "wifiDenied"
                    case .localNetworkDenied: fields["unsatisfiedReason"] = "localNetworkDenied"
                    default: fields["unsatisfiedReason"] = String(describing: path.unsatisfiedReason)
                    }
                }
                let snapshot = fields
                Task { @MainActor [weak self] in
                    guard let self, self.requested, self.sessionID == generation else { return }
                    if scope == "cellular" { self.cellularStatus = state }
                    else { self.networkStatus = state }
                    self.networkSnapshots[scope] = SurveyNetworkSnapshot(fields: snapshot, observedAt: observedAt)
                    self.record("networkPath", fields: snapshot, date: observedAt)
                }
            }
            networkMonitors.append(monitor)
            monitor.start(queue: DispatchQueue(label: "com.rhome.patconext.survey.\(scope)"))
        }
    }

    private func stopNetworkMonitoring() {
        for monitor in networkMonitors {
            monitor.pathUpdateHandler = nil
            monitor.cancel()
        }
        networkMonitors.removeAll()
        cellularStatus = "Not monitoring"
        networkStatus = "Not monitoring"
    }

    private func updateState() {
        guard BluetoothReleaseAvailability.isEnabled else { return }
        guard requested, bluetoothRequested, let central else { return }
        let state: String
        switch central.state {
        case .poweredOn: state = "Bluetooth on"
        case .poweredOff: state = "Bluetooth off"
        case .unauthorized: state = "Bluetooth permission denied"
        case .unsupported: state = "Bluetooth unavailable"
        case .resetting: state = "Bluetooth resetting"
        case .unknown: state = "Waiting for Bluetooth"
        @unknown default: state = "Unknown Bluetooth state"
        }
        record("bluetoothState", fields: ["state": state])
        guard requested else { return }
        if central.state == .poweredOn {
            central.scanForPeripherals(withServices: nil,
                                      options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            scanning = true
            status = "Scanning"
            record("scanStarted", fields: [:])
        } else if central.state == .unknown || central.state == .resetting {
            scanning = false
            status = state
        } else {
            central.stopScan()
            scanning = false
            status = state
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard scanning else { return }
        let now = Date()
        if let previous = lastSamples[peripheral.identifier], now.timeIntervalSince(previous) < 2 { return }
        if lastSamples[peripheral.identifier] == nil && lastSamples.count >= 1_000 {
            stop(reason: "Device limit reached")
            return
        }
        lastSamples[peripheral.identifier] = now
        var fields = ["peripheralID": peripheral.identifier.uuidString]
        if RSSI.intValue != 127 { fields["rssiDBm"] = RSSI.stringValue }
        if let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String {
            fields["advertisedName"] = name
        }
        for (key, label) in [(CBAdvertisementDataServiceUUIDsKey, "serviceUUIDs"),
                             (CBAdvertisementDataOverflowServiceUUIDsKey, "overflowServiceUUIDs"),
                             (CBAdvertisementDataSolicitedServiceUUIDsKey, "solicitedServiceUUIDs")] {
            if let values = advertisementData[key] as? [CBUUID] {
                fields[label] = values.map(\.uuidString).sorted().joined(separator: ",")
            }
        }
        if let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            fields["manufacturerDataBase64"] = data.base64EncodedString()
        }
        if let services = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            for (id, data) in services { fields["serviceDataBase64.\(id.uuidString)"] = data.base64EncodedString() }
        }
        if let value = advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber {
            fields["txPowerDBm"] = value.stringValue
        }
        if let value = advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber {
            fields["connectable"] = value.boolValue ? "true" : "false"
        }
        if var device = devices[peripheral.identifier.uuidString] {
            device.update(fields: fields, at: now)
            devices[device.id] = device
        } else {
            devices[peripheral.identifier.uuidString] = SurveyDeviceSnapshot(
                id: peripheral.identifier.uuidString, fields: fields, at: now)
        }
        if devices[peripheral.identifier.uuidString]?.isExcluded(
            phonesAndTablets: excludePhonesAndTablets, accessories: excludeAccessories) == true { return }
        record("advertisement", fields: fields, date: now)
    }

    private struct Event: Encodable {
        let schemaVersion = 1
        let sessionID: String
        let timestamp: String
        let type: String
        let fields: [String: String]
    }

    private func record(_ type: String, fields: [String: String], date: Date = Date()) {
        guard eventCount < Self.captureLimit else {
            central?.stopScan()
            stopNetworkMonitoring()
            scanning = false
            requested = false
            status = "Log full; export and clear to continue"
            return
        }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            formatter.timeZone = .gmt
            let timestamp = formatter.string(from: date)
            var data = try encoder.encode(Event(sessionID: sessionID, timestamp: timestamp, type: type, fields: fields))
            data.append(10)
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                try Data().write(to: fileURL, options: [.atomic, .completeFileProtection])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var url = fileURL
                try url.setResourceValues(values)
            }
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            eventCount += 1
            if eventCount == Self.captureLimit {
                central?.stopScan()
                stopNetworkMonitoring()
                scanning = false
                requested = false
                status = "Log full; export and clear to continue"
            }
        } catch {
            central?.stopScan()
            stopNetworkMonitoring()
            scanning = false
            requested = false
            status = "Recording failed"
            self.error = error.localizedDescription
        }
    }
}

struct BluetoothSurveyView: View {
    let stations: [Station]
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var survey = BluetoothSurvey()
    @State private var stationID = ""
    @State private var confirmClear = false
    @State private var includeBluetooth = true
    @State private var showCopyResult = false
    @State private var copySucceeded = false
    @State private var copyMessage = ""

    var body: some View {
        List {
            PATCOBrandedSection {
                ForEach(BluetoothStationEvidence.undergroundStations.sorted(), id: \.self) { station in
                    LabeledContent(station, value: BluetoothStationEvidence.unsupportedStations.contains(station)
                        ? "No reliable signal yet" : "Signal registered")
                }
            } header: { Text("Experimental station coverage") } footer: {
                Text("Registered signals use surveyed device IDs and exact manufacturer fingerprints. Reception varies by trip. Only directly detected stations are marked; missing stops and departure times are not inferred.")
            }
            PATCOBrandedSection {
                LabeledContent("Bluetooth", value: survey.status)
                LabeledContent("Cellular path", value: survey.cellularStatus)
                LabeledContent("Network path", value: survey.networkStatus)
                LabeledContent("Recorded events", value: String(survey.eventCount))
                Toggle("Include Bluetooth", isOn: $includeBluetooth)
                    .disabled(survey.requested)
                    .accessibilityIdentifier("survey.includeBluetooth")
                Toggle("Exclude likely phones/tablets", isOn: $survey.excludePhonesAndTablets)
                    .disabled(survey.requested)
                    .accessibilityIdentifier("survey.excludePhonesAndTablets")
                Toggle("Exclude likely audio accessories, keyboards and mice", isOn: $survey.excludeAccessories)
                    .disabled(survey.requested)
                    .accessibilityIdentifier("survey.excludeAccessories")
                Button {
                    if survey.requested { survey.stop() } else { survey.start(includeBluetooth: includeBluetooth) }
                } label: {
                    Label(survey.requested ? "Stop survey" : "Start survey",
                          systemImage: survey.requested ? "stop.fill" : "record.circle")
                }
                .disabled(!survey.requested && survey.eventCount >= BluetoothSurvey.captureLimit)
                .accessibilityIdentifier("bluetoothSurvey.startStop")
                if let error = survey.error { Text(error).foregroundStyle(.red) }
            } footer: {
                Text("Opt-in, foreground-only research. Stops when this screen closes or the app becomes inactive. No effect on trip tracking. Unknown-UUID iBeacons may not appear. Network paths are not signal strength, tower identity, or proof of internet access.")
            }
            PATCOBrandedSection("Station markers") {
                Picker("Station", selection: $stationID) {
                    Text("Select station").tag("")
                    ForEach(stations) { station in Text(station.name).tag(station.id) }
                }
                ForEach(["Arrival", "Departure"], id: \.self) { event in
                    Button {
                        if let station = stations.first(where: { $0.id == stationID }) {
                            survey.mark(station: station, event: event)
                        }
                    } label: {
                        Label("Mark \(event.lowercased())", systemImage: event == "Arrival" ? "arrow.down.left" : "arrow.up.right")
                    }
                    .disabled(!survey.requested || stationID.isEmpty)
                }
                ForEach(Array(survey.recent.enumerated()), id: \.offset) { _, marker in Text(marker).font(.footnote) }
            }
            PATCOBrandedSection {
                if survey.eventCount > 0 && !survey.requested {
                    Button {
                        do {
                            let text = try String(contentsOf: survey.fileURL, encoding: .utf8)
                            guard !text.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                            UIPasteboard.general.string = text
                            copySucceeded = true
                            copyMessage = "Survey data copied as text. You can paste it into your chat."
                        } catch {
                            copySucceeded = false
                            copyMessage = "Could not read the survey data. Your existing clipboard has not been changed."
                        }
                        showCopyResult = true
                    } label: {
                        Label("Copy survey text", systemImage: "doc.on.doc")
                    }
                    .accessibilityIdentifier("survey.copyText")
                    ShareLink(item: survey.fileURL) { Label("Export survey", systemImage: "square.and.arrow.up") }
                }
                Button(role: .destructive) { confirmClear = true } label: {
                    Label("Clear survey", systemImage: "trash")
                }
                .disabled(survey.requested || survey.eventCount == 0)
            } footer: {
                Text("Stored locally, up to \(BluetoothSurvey.captureLimit.formatted()) events. Exports include network availability changes, nearby device identifiers, advertised names and data, Bluetooth signal strength, times, and manually selected stations. These may reveal travel history and nearby devices. No automatic upload. Stop before exporting.")
            }
            PATCOBrandedSection(survey.requested ? "Connectivity" : "Last connectivity observations") {
                ForEach(["cellular", "default"], id: \.self) { scope in
                    if let snapshot = survey.networkSnapshots[scope] {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(scope == "cellular" ? "Cellular-only path" : "Default network path")
                                .font(.headline)
                            LabeledContent("State", value: snapshot.status)
                            LabeledContent("Interface", value: snapshot.interfaces)
                            if let reason = snapshot.reason { LabeledContent("Reason", value: reason) }
                            LabeledContent("Low Data Mode", value: snapshot.fields["isConstrained"] == "true" ? "Yes" : "No")
                            LabeledContent("Expensive path", value: snapshot.fields["isExpensive"] == "true" ? "Yes" : "No")
                            Text("Updated \(snapshot.observedAt.formatted(date: .omitted, time: .standard))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .font(.subheadline)
                        .accessibilityIdentifier("survey.connectivity.\(scope)")
                    } else {
                        LabeledContent(scope == "cellular" ? "Cellular-only path" : "Default network path",
                                       value: survey.requested ? "Waiting for update" : "Not monitoring")
                    }
                }
                Text("Individual cellular towers, antenna identifiers, and cellular signal strength are not available.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            PATCOBrandedSection("Bluetooth devices") {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let excluded = survey.devices.values.filter {
                        $0.isExcluded(phonesAndTablets: survey.excludePhonesAndTablets, accessories: survey.excludeAccessories)
                    }.count
                    let ordered = survey.devices.values.filter {
                        !$0.isExcluded(phonesAndTablets: survey.excludePhonesAndTablets, accessories: survey.excludeAccessories)
                    }.sorted {
                        $0.firstSeen == $1.firstSeen ? $0.id < $1.id : $0.firstSeen < $1.firstSeen
                    }
                    let current = ordered.filter { survey.scanning && $0.isRecent(at: context.date) }
                    let earlier = ordered.filter { !survey.scanning || !$0.isRecent(at: context.date) }
                    VStack(alignment: .leading, spacing: 12) {
                        Text("\(current.count) recent signals")
                            .font(.headline)
                            .accessibilityIdentifier("survey.recentDeviceCount")
                        if survey.excludePhonesAndTablets || survey.excludeAccessories {
                            Text("\(excluded) devices excluded by name filters")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if current.isEmpty {
                            Text(survey.scanning ? "No advertisements received in the last 15 seconds." : "Not scanning")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(current) { device in
                            deviceRow(device, at: context.date)
                            Divider()
                        }
                        if !earlier.isEmpty {
                            DisclosureGroup("Earlier observations (\(earlier.count))") {
                                ForEach(earlier) { device in
                                    deviceRow(device, at: context.date)
                                    Divider()
                                }
                            }
                        }
                    }
                }
                Text("Recent means an advertisement was received within 15 seconds, not a connection or a confirmed station beacon.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Filters use advertised names, not verified device types. Unknown devices remain. Previously recorded entries are unchanged.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Wireless Survey")
        .scrollContentBackground(.hidden)
        .modifier(PATCOBrandedTabSurface())
        .toolbar(.visible, for: .navigationBar)
        .patcoDialog(copySucceeded ? "Survey copied" : "Unable to copy survey",
                     isPresented: $showCopyResult, message: copyMessage, cancel: "OK", action: {})
        .onDisappear { survey.stop(reason: "Survey screen closed") }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { survey.stop(reason: "App inactive or screen locked") }
        }
        .patcoDialog("Delete all wireless survey records?", isPresented: $confirmClear,
                     confirm: "Delete survey", destructive: true, action: { survey.clear() })
    }

    private func deviceRow(_ device: SurveyDeviceSnapshot, at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(device.name ?? "Unnamed device").font(.headline)
            Text(device.id).font(.caption.monospaced()).textSelection(.enabled)
            Text(device.rssi.map { "\($0) dBm" } ?? "Signal strength unavailable")
                .font(.subheadline.monospacedDigit())
            Text("Last seen \(max(0, Int(now.timeIntervalSince(device.lastSeen)))) sec ago")
                .font(.caption).foregroundStyle(.secondary)
            if !device.services.isEmpty {
                Text("Services: \(device.services.joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
