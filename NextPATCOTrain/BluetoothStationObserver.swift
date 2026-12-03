import Combine
import CoreLocation
import Foundation

#if PATCO_BLUETOOTH_ENABLED
import CoreBluetooth

// Observation only: this object has no route or arrival mutation dependencies.
@MainActor
final class BluetoothStationObserver: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate {
    static let shared = BluetoothStationObserver()
    @Published private(set) var status = "Bluetooth waits for trip tracking"
    @Published private(set) var marks: BluetoothStationMarks?
    private var central: CBCentralManager?
    private var session: JourneyProgressSession?
    private var foreground = false
    private var location: CLLocation?
    private var evidence = BluetoothStationEvidence()
    private var timer: Task<Void, Never>?
    private var lastLogged: [String: (date: Date, sustained: Bool)] = [:]

    func update(session: JourneyProgressSession?, foreground: Bool, location: CLLocation?) {
        guard BluetoothReleaseAvailability.isEnabled else { return }
        if self.session?.key != session?.key {
            stop()
            if let key = session?.key {
                let saved = UserDefaults.standard.data(forKey: "bluetoothStationMarks")
                    .flatMap { try? JSONDecoder().decode(BluetoothStationMarks.self, from: $0) }
                marks = saved?.sessionKey == key ? saved : BluetoothStationMarks(sessionKey: key)
            } else {
                marks = nil
            }
        }
        self.session = session
        self.foreground = foreground
        self.location = location
        reconcile()
    }

    private var allowed: Bool {
        BluetoothReleaseAvailability.isEnabled && BluetoothStationTestPolicy.canScan(foreground: foreground, session: session, location: location, now: Date())
    }

    private func reconcile() {
        guard BluetoothReleaseAvailability.isEnabled else { return }
        guard BluetoothStationTestPolicy.shouldMonitor(foreground: foreground, session: session, now: Date()) else {
            stop()
            setStatus(session?.isActive() != true
                ? "Bluetooth waits for trip tracking"
                : !BluetoothStationTestPolicy.hasCandidates(session: session) ? "No registered Bluetooth signals for this route"
                : "Bluetooth paused while app is closed")
            return
        }
        // Keep checking freshness even while GPS is usable, so a stale fix can
        // activate fallback without another location callback.
        if timer == nil {
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                    catch { return }
                    self?.tick()
                }
            }
        }
        guard allowed else {
            stopScanning()
            setStatus("Location available; Bluetooth not scanning")
            return
        }
        if central == nil {
            setStatus("Waiting for Bluetooth permission")
            // Creating a manager may prompt; wait until the user enables trip tracking.
            central = CBCentralManager(delegate: self, queue: .main,
                options: [CBCentralManagerOptionShowPowerAlertKey: false])
            return
        }
        guard let central else { return }
        switch central.state {
        case .poweredOn:
            guard !central.isScanning else { return }
            evidence = BluetoothStationEvidence()
            lastLogged = [:]
            central.scanForPeripherals(withServices: [CBUUID(string: "00009800-0000-1000-8000-00177A000002")],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            setStatus("Listening for Bluetooth station signals")
        case .poweredOff: stopScanning(); setStatus("Bluetooth is off")
        case .unauthorized: stopScanning(); setStatus("Bluetooth permission is off in Settings")
        case .unsupported: stopScanning(); setStatus("Bluetooth unavailable")
        case .unknown, .resetting: stopScanning(); setStatus("Waiting for Bluetooth")
        @unknown default: stopScanning(); setStatus("Bluetooth unavailable")
        }
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        stopScanning()
    }

    private func stopScanning() {
        if central?.isScanning == true { central?.stopScan() }
        evidence = BluetoothStationEvidence()
        lastLogged = [:]
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) { reconcile() }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard allowed, central.isScanning, let session else { return }
        let now = Date()
        let stations = Set([session.originName, session.destinationName] + session.stops.map(\.name))
        guard let reading = evidence.observe(peripheralID: peripheral.identifier.uuidString,
            rssi: RSSI.intValue, at: now, routeStations: stations) else { return }
        let before = marks
        marks?.record(reading, sessionKey: session.key,
            ambiguous: evidence.current(at: now).filter(\.sustained).count > 1)
        if let marks, marks != before {
            UserDefaults.standard.set(try? JSONEncoder().encode(marks), forKey: "bluetoothStationMarks")
            record("Station marked by Bluetooth", detail: "\(reading.candidate.station); nearby signal detected; arrival not confirmed",
                at: now, observed: true)
        }
        let previous = lastLogged[reading.candidate.peripheralID]
        if previous == nil || previous?.sustained != reading.sustained
            || now.timeIntervalSince(previous!.date) >= 15 {
            lastLogged[reading.candidate.peripheralID] = (now, reading.sustained)
            record(reading.sustained ? "Bluetooth station candidate" : "Bluetooth station signal",
                detail: "\(reading.candidate.station); device \(reading.candidate.peripheralID); RSSI \(reading.rssi) dBm; \(reading.count) readings over \(Int(now.timeIntervalSince(reading.firstSeen))) sec; observation only, not an arrival confirmation",
                at: now, observed: true)
        }
        refreshStatus(now: now)
    }

    private func tick() {
        reconcile()
        if allowed, central?.isScanning == true { refreshStatus(now: Date()) }
    }

    private func refreshStatus(now: Date) {
        let current = evidence.current(at: now)
        let sustained = current.filter(\.sustained)
        if sustained.count > 1 {
            setStatus("Multiple Bluetooth station signals nearby")
        } else if let reading = sustained.first {
            setStatus("Bluetooth detected: \(reading.candidate.station)")
        } else if let reading = current.first {
            setStatus("Checking Bluetooth signal: \(reading.candidate.station)")
        } else {
            setStatus("Listening for Bluetooth station signals")
        }
    }

    private func setStatus(_ value: String) {
        guard status != value else { return }
        status = value
        record("Bluetooth station test", detail: value, at: Date())
    }

    private func record(_ title: String, detail: String, at date: Date, observed: Bool = false) {
        let context = DiagnosticContext(component: "app.bluetooth.station-test", journeyID: session?.key,
            observationTimestamp: date, confidence: .unknown, decision: observed ? .observed : .informational)
        SharedStorageExecutor.enqueue { ArrivalDiagnostics.record(title, detail: detail, context: context) }
    }
}
#else
// Keep callers inert without linking any Bluetooth APIs in the 1.4 binary.
@MainActor
final class BluetoothStationObserver: ObservableObject {
    static let shared = BluetoothStationObserver()
    let status = ""
    let marks: BluetoothStationMarks? = nil
    func update(session: JourneyProgressSession?, foreground: Bool, location: CLLocation?) {}
}
#endif
