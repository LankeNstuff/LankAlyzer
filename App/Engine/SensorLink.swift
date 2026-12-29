import CoreBluetooth
import Foundation
import LankCore

/// Bluetooth connection to the optional sensor. Creating it is what makes iOS ask for Bluetooth access,
/// so that only happens once the person wants a sensor. Main thread only.
final class SensorLink: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onState: ((SensorState) -> Void)?
    var onMessage: ((Data) -> Void)?

    private static let service = CBUUID(string: SensorProtocol.serviceUUID)
    private static let events = CBUUID(string: SensorProtocol.eventsUUID)
    private static let controls = CBUUID(string: SensorProtocol.controlUUID)

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var control: CBCharacteristic?
    private var wanted = false
    private var command = SensorProtocol.Command.scanAll
    private var watchdog: DispatchWorkItem?

    func start() {
        guard !wanted else { return }
        wanted = true
        onState?(.searching)
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        } else {
            search()
        }
    }

    func stop() {
        wanted = false
        write(.stop)
        command = .scanAll
        central.map { if $0.state == .poweredOn { $0.stopScan() } }
        release()
    }

    /// Remembered, so the sensor is told again after it reconnects.
    func send(_ c: SensorProtocol.Command) {
        command = c
        write(c)
    }

    private func write(_ c: SensorProtocol.Command) {
        guard let p = peripheral, let ch = control else { return }
        p.writeValue(SensorProtocol.encode(c), for: ch, type: ch.properties.contains(.write) ? .withResponse : .withoutResponse)
    }

    private func search() {
        guard wanted, peripheral == nil, let c = central, c.state == .poweredOn else { return }
        onState?(.searching)
        c.scanForPeripherals(withServices: [Self.service], options: nil)
    }

    private func release() {
        watchdog?.cancel()
        watchdog = nil
        control = nil
        guard let p = peripheral else { return }
        peripheral = nil
        p.delegate = nil
        if central?.state == .poweredOn { central?.cancelPeripheralConnection(p) }
    }

    private func retry() {
        release()
        guard wanted else { return }
        onState?(.searching)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.search() }
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        guard wanted else { return }
        switch c.state {
        case .poweredOn:
            search()
            return
        case .poweredOff: onState?(.bluetoothUnavailable("Bluetooth is turned off."))
        case .unauthorized: onState?(.bluetoothUnavailable("Bluetooth is not allowed for LankAlyzer. You can change this in Settings."))
        case .unsupported: onState?(.bluetoothUnavailable("This device has no Bluetooth."))
        default: onState?(.searching)
        }
        release()
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        guard wanted, peripheral == nil else { return }
        c.stopScan()
        peripheral = p
        p.delegate = self
        onState?(.connecting)
        c.connect(p, options: nil)
        // Connecting never times out by itself.
        let w = DispatchWorkItem { [weak self] in self?.retry() }
        watchdog = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: w)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        guard p === peripheral else { return }
        p.discoverServices([Self.service])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        if p === peripheral { retry() }
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        if p === peripheral { retry() }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === peripheral else { return }
        guard let s = p.services?.first(where: { $0.uuid == Self.service }) else { retry(); return }
        p.discoverCharacteristics([Self.events, Self.controls], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard p === peripheral else { return }
        control = service.characteristics?.first { $0.uuid == Self.controls }
        guard let e = service.characteristics?.first(where: { $0.uuid == Self.events }) else { retry(); return }
        p.setNotifyValue(true, for: e)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard p === peripheral, characteristic.uuid == Self.events else { return }
        guard characteristic.isNotifying else { retry(); return }
        watchdog?.cancel()
        watchdog = nil
        onState?(.connected(name: p.name.flatMap { BonjourSighting.clean($0) } ?? "Sensor"))
        write(command)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard p === peripheral, characteristic.uuid == Self.events, let data = characteristic.value else { return }
        onMessage?(data)
    }

    func peripheral(_ p: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        if p === peripheral, invalidatedServices.contains(where: { $0.uuid == Self.service }) { retry() }
    }
}
