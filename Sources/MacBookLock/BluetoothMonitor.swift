import CoreBluetooth
import Foundation

/// Finds nearby Bluetooth LE devices and reports the signal strength of the chosen one.
///
/// For the chosen device it does two things at once:
/// * keeps a connection open and reads its RSSI every couple of seconds (precise), and
/// * while not connected, scans and uses the RSSI of its advertisements (fallback).
@MainActor
@Observable
final class BluetoothMonitor: NSObject {
    struct Device: Identifiable, Equatable {
        let id: UUID
        var name: String?
        var rssi: Int
        var isApple: Bool
        var lastSeen: Date

        var displayName: String {
            if let name, !name.isEmpty { return name }
            return isApple ? "Unnamed Apple device" : "Unnamed device"
        }
    }

    private(set) var managerState: CBManagerState = .unknown
    private(set) var nearbyDevices: [Device] = []
    private(set) var isConnected = false
    private(set) var lastRSSI: Int?
    private(set) var connectedName: String? {
        didSet {
            if let connectedName, !connectedName.isEmpty, connectedName != oldValue {
                onNameChange?(connectedName)
            }
        }
    }

    var authorization: CBManagerAuthorization { CBCentralManager.authorization }

    /// Called with each RSSI reading (dBm) of the monitored device.
    @ObservationIgnored var onReading: (@MainActor (Int) -> Void)?
    /// Called when the connected device reports its name.
    @ObservationIgnored var onNameChange: (@MainActor (String) -> Void)?

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var targetID: UUID?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var rssiTimer: Timer?
    @ObservationIgnored private var listTimer: Timer?
    @ObservationIgnored private var discoveryClients = 0
    @ObservationIgnored private var found: [UUID: Device] = [:]

    private static let rssiInterval: TimeInterval = 2
    private static let appleCompanyID: UInt16 = 0x004C

    /// Creating the central manager is what triggers the Bluetooth permission prompt.
    func start() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    /// Choose which device to follow, or nil to follow none.
    func monitor(_ id: UUID?) {
        guard id != targetID else { return }
        if let peripheral, let central {
            central.cancelPeripheralConnection(peripheral)
        }
        stopRSSITimer()
        peripheral = nil
        isConnected = false
        lastRSSI = nil
        connectedName = nil
        targetID = id
        connectIfPossible()
        updateScanning()
    }

    /// Start listing nearby devices (for the device picker). Balance with `endDiscovery()`.
    func beginDiscovery() {
        discoveryClients += 1
        guard discoveryClients == 1 else { return }
        found.removeAll()
        nearbyDevices = []
        // Timers run on the main run loop, so their callbacks are on the main actor.
        listTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.publishDeviceList() }
        }
        updateScanning()
    }

    func endDiscovery() {
        guard discoveryClients > 0 else { return }
        discoveryClients -= 1
        guard discoveryClients == 0 else { return }
        listTimer?.invalidate()
        listTimer = nil
        updateScanning()
    }

    // MARK: - Private

    private func publishDeviceList() {
        let cutoff = Date().addingTimeInterval(-15)
        found = found.filter { $0.value.lastSeen >= cutoff }
        nearbyDevices = found.values.sorted { $0.rssi > $1.rssi }
    }

    private func connectIfPossible() {
        guard let central, central.state == .poweredOn, let targetID else { return }
        if peripheral == nil {
            peripheral = central.retrievePeripherals(withIdentifiers: [targetID]).first
            peripheral?.delegate = self
        }
        if let peripheral, peripheral.state == .disconnected {
            // A pending connect never times out: it completes whenever the device is in range.
            central.connect(peripheral)
        }
    }

    private func updateScanning() {
        guard let central, central.state == .poweredOn else { return }
        let wantScan = discoveryClients > 0 || (targetID != nil && !isConnected)
        if wantScan && !central.isScanning {
            central.scanForPeripherals(
                withServices: nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
            )
        } else if !wantScan && central.isScanning {
            central.stopScan()
        }
    }

    private func startRSSITimer() {
        stopRSSITimer()
        rssiTimer = Timer.scheduledTimer(withTimeInterval: Self.rssiInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.readRSSIIfConnected() }
        }
        peripheral?.readRSSI()
    }

    private func readRSSIIfConnected() {
        guard let peripheral, peripheral.state == .connected else { return }
        peripheral.readRSSI()
    }

    private func stopRSSITimer() {
        rssiTimer?.invalidate()
        rssiTimer = nil
    }

    private func report(_ rssi: Int) {
        // CoreBluetooth uses 127 for "no value".
        guard rssi < 0 else { return }
        lastRSSI = rssi
        onReading?(rssi)
    }

    private func handleDisconnect(_ peripheral: CBPeripheral) {
        guard peripheral.identifier == targetID else { return }
        if isConnected { AppLog.info("Disconnected from \(peripheral.name ?? "device")") }
        isConnected = false
        stopRSSITimer()
        updateScanning()
        // Try again shortly; the device may have just gone out of range.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.connectIfPossible()
        }
    }

    private static func describe(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "on"
        case .poweredOff: return "off"
        case .unauthorized: return "not allowed (check Privacy & Security › Bluetooth)"
        case .unsupported: return "unsupported"
        case .resetting: return "resetting"
        case .unknown: return "unknown"
        @unknown default: return "state \(state.rawValue)"
        }
    }

    private static func isApple(_ advertisementData: [String: Any]) -> Bool {
        guard let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data else { return false }
        guard data.count >= 2 else { return false }
        let companyID = UInt16(data[data.startIndex]) | (UInt16(data[data.startIndex + 1]) << 8)
        return companyID == appleCompanyID
    }
}

// The central manager delivers callbacks on the main queue (see `start()`), so the
// main-actor methods below can serve these nonisolated protocols. `@preconcurrency`
// makes Swift check that at run time instead of rejecting the conformance.
extension BluetoothMonitor: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        managerState = central.state
        AppLog.info("Bluetooth state: \(Self.describe(central.state))")
        if central.state == .poweredOn {
            connectIfPossible()
            updateScanning()
        } else {
            // Peripheral objects are invalid after Bluetooth turns off.
            stopRSSITimer()
            peripheral = nil
            isConnected = false
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssi = RSSI.intValue
        let id = peripheral.identifier

        if discoveryClients > 0, rssi < 0 {
            let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
            var device = found[id] ?? Device(id: id, name: name, rssi: rssi, isApple: false, lastSeen: Date())
            device.name = name ?? device.name
            // Light smoothing so the list does not jump around.
            device.rssi = found[id] == nil ? rssi : (device.rssi * 2 + rssi) / 3
            device.isApple = device.isApple || Self.isApple(advertisementData)
            device.lastSeen = Date()
            found[id] = device
        }

        guard id == targetID else { return }
        if self.peripheral == nil {
            self.peripheral = peripheral
            peripheral.delegate = self
        }
        if !isConnected {
            report(rssi)
            if peripheral.state == .disconnected {
                central.connect(peripheral)
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral.identifier == targetID else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        isConnected = true
        connectedName = peripheral.name
        AppLog.info("Connected to \(peripheral.name ?? "device") [\(peripheral.identifier.uuidString)]")
        startRSSITimer()
        updateScanning()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        handleDisconnect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        handleDisconnect(peripheral)
    }
}

extension BluetoothMonitor: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil, peripheral.identifier == targetID else { return }
        report(RSSI.intValue)
    }

    func peripheralDidUpdateName(_ peripheral: CBPeripheral) {
        if peripheral.identifier == targetID { connectedName = peripheral.name }
    }
}
