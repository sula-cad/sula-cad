import AudioToolbox
import CoreBluetooth
import Foundation

/// Связь с дальномером Bosch GLM 50-27 C / CG по Bluetooth LE.
/// Протокол Bosch не публикует. Адреса и команда взяты из открытых проектов:
/// после команды C0 55 02 01 00 1A прибор сам присылает каждый замер,
/// кадр начинается с C0 55 10 (обычно дальше 06), расстояние в метрах лежит в байтах 7-10 (Float32 LE).
final class Laser: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    var onState: ((String, Bool) -> Void)?
    /// Миллиметры, край прибора (0 передний, 1 штатив, 2 задний) и признак обычной длины.
    var onMeasure: ((Double, Int, Bool) -> Void)?

    private let service = CBUUID(string: "02A6C0D0-0451-4000-B000-FB3210111989")
    private let channel = CBUUID(string: "02A6C0D1-0451-4000-B000-FB3210111989")
    private let autoSend = Data([0xC0, 0x55, 0x02, 0x01, 0x00, 0x1A])
    /// Нажатие кнопки замера с телефона: первый раз включает луч, второй меряет.
    private let trigger = Data([0xC0, 0x56, 0x01, 0x00, 0x1E])
    private var link: CBCharacteristic?
    private let savedKey = "laserOn"

    private var central: CBCentralManager?
    private var device: CBPeripheral?
    private var wanted = false
    private var text = "Дальномер не подключён"
    private var ready = false

    /// Пользователь нажал «Подключить».
    func start() {
        UserDefaults.standard.set(true, forKey: savedKey)
        wanted = true
        if central == nil {
            central = CBCentralManager(delegate: self, queue: nil)
        } else if device == nil {
            scan()
        } else {
            onState?(text, ready)
        }
    }

    /// Запуск приложения: подключаемся сами, если раньше уже подключались.
    func resume() {
        if UserDefaults.standard.bool(forKey: savedKey) {
            start()
        } else {
            onState?(text, ready)
        }
    }

    func shoot() -> Bool {
        guard ready, let d = device, let c = link else { return false }
        send(trigger, to: c, on: d)
        return true
    }

    private func send(_ data: Data, to c: CBCharacteristic, on d: CBPeripheral) {
        let type: CBCharacteristicWriteType = c.properties.contains(.write) ? .withResponse : .withoutResponse
        d.writeValue(data, for: c, type: type)
    }

    func stop() {
        UserDefaults.standard.set(false, forKey: savedKey)
        wanted = false
        central?.stopScan()
        if let d = device { central?.cancelPeripheralConnection(d) }
        device = nil
        report("Дальномер отключён", false)
    }

    private func report(_ message: String, _ isReady: Bool) {
        text = message
        ready = isReady
        onState?(message, isReady)
    }

    private func scan() {
        guard wanted, let c = central, c.state == .poweredOn else { return }
        report("Ищу дальномер. Включите на нём Bluetooth", false)
        c.scanForPeripherals(withServices: nil, options: nil)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            device = nil
            scan()
        case .poweredOff:
            device = nil
            report("Включите Bluetooth на iPhone", false)
        case .unauthorized:
            report("Разрешите Bluetooth: Настройки, Замер", false)
        default:
            report("Bluetooth недоступен", false)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard device == nil, wanted else { return }
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = (localName ?? peripheral.name ?? "").uppercased()
        guard services.contains(service) || name.contains("GLM") else { return }
        central.stopScan()
        device = peripheral
        peripheral.delegate = self
        report("Подключаюсь", false)
        central.connect(peripheral, options: nil)
        // Прибор может ответить на поиск и сразу уснуть: через 12 секунд ищем заново.
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self = self, self.device === peripheral, !self.ready else { return }
            central.cancelPeripheralConnection(peripheral)
            self.device = nil
            self.scan()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        lost(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        lost(peripheral)
    }

    private func lost(_ peripheral: CBPeripheral) {
        guard device === peripheral else { return }
        device = nil
        ready = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            if self?.device == nil { self?.scan() }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = peripheral.services?.first(where: { $0.uuid == service }) else {
            report("Этот дальномер не поддерживается", false)
            return
        }
        peripheral.discoverCharacteristics([channel], for: s)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let c = service.characteristics?.first(where: { $0.uuid == channel }) else {
            report("Этот дальномер не поддерживается", false)
            return
        }
        peripheral.setNotifyValue(true, for: c)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.isNotifying else {
            report("Дальномер не разрешил связь. Выключите и включите его", false)
            return
        }
        link = characteristic
        send(autoSend, to: characteristic, on: peripheral)
        report("Дальномер подключён", true)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        let bytes = [UInt8](data)
        if let mm = Laser.millimetres(bytes) {
            // Байт 3: младшие два бита край прибора, остальные режим (1 = обычная длина).
            // Bosch это не описывает, поэтому край можно задать и вручную.
            AudioServicesPlaySystemSound(1057)
            onMeasure?(mm, Int(bytes[3] & 3), bytes[3] >> 2 == 1)
        }
    }

    static func millimetres(_ b: [UInt8]) -> Double? {
        guard b.count >= 11, b[0] == 0xC0, b[1] == 0x55, b[2] == 0x10 else { return nil }
        var bits: UInt32 = 0
        for i in 0..<4 { bits |= UInt32(b[7 + i]) << UInt32(8 * i) }
        let metres = Double(Float(bitPattern: bits))
        guard metres.isFinite, metres >= 0.03, metres <= 60 else { return nil }
        return (metres * 10000).rounded() / 10
    }
}
