import SwiftUI
import Foundation
import CoreBluetooth
import Combine

extension Data {
    init?(hexString: String) {
        let clean = hexString
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .uppercased()

        guard clean.count % 2 == 0 else { return nil }

        var data = Data()
        var index = clean.startIndex

        while index < clean.endIndex {
            let next = clean.index(index, offsetBy: 2)
            let byteString = String(clean[index..<next])
            guard let byte = UInt8(byteString, radix: 16) else { return nil }
            data.append(byte)
            index = next
        }

        self = data
    }

    var hexString: String {
        map { String(format: "%02X", $0) }.joined()
    }
}

struct BLEDevice: Identifiable {
    let id: UUID
    let name: String
    let rssi: Int
    let peripheral: CBPeripheral
}

final class BLEManager: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var devices: [BLEDevice] = []
    @Published var isScanning: Bool = false
    @Published var connectedName: String = "未连接"
    @Published var logs: [String] = []
    @Published var writableCount: Int = 0

    private var central: CBCentralManager!
    private var connectedPeripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?

    private let ninebotWriteUUID = "6E400002-0000-0000-006E-696E65626F74"
    private let ninebotNotifyUUID = "6E400003-0000-0000-006E-696E65626F74"

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            log("蓝牙已就绪")
        case .poweredOff:
            log("蓝牙未开启")
        case .unauthorized:
            log("蓝牙权限未授权")
        case .unsupported:
            log("设备不支持 BLE")
        default:
            log("蓝牙状态: \(central.state.rawValue)")
        }
    }

    func startScan() {
        guard central.state == .poweredOn else {
            log("蓝牙未就绪，无法扫描")
            return
        }
        devices.removeAll()
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
        isScanning = true
        log("开始扫描")
    }

    func stopScan() {
        central.stopScan()
        isScanning = false
        log("停止扫描")
    }

    func connect(_ device: BLEDevice) {
        stopScan()
        connectedPeripheral = device.peripheral
        device.peripheral.delegate = self
        central.connect(device.peripheral, options: nil)
        log("连接中: \(device.name)")
    }

    func disconnect() {
        guard let peripheral = connectedPeripheral else { return }
        central.cancelPeripheralConnection(peripheral)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let name = peripheral.name ?? advName ?? "未知设备"

        if !devices.contains(where: { $0.id == peripheral.identifier }) {
            devices.append(
                BLEDevice(
                    id: peripheral.identifier,
                    name: name,
                    rssi: RSSI.intValue,
                    peripheral: peripheral
                )
            )
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectedName = peripheral.name ?? "已连接"
        log("已连接: \(connectedName)")
        peripheral.discoverServices(nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        log("连接失败: \(error?.localizedDescription ?? "未知错误")")
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        connectedName = "未连接"
        writeCharacteristic = nil
        notifyCharacteristic = nil
        writableCount = 0
        log("已断开: \(error?.localizedDescription ?? "正常断开")")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            log("发现服务失败: \(error.localizedDescription)")
            return
        }
        for service in peripheral.services ?? [] {
            log("服务: \(service.uuid.uuidString)")
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error {
            log("发现特征失败: \(error.localizedDescription)")
            return
        }

        for characteristic in service.characteristics ?? [] {
            let uuid = characteristic.uuid.uuidString.uppercased()
            let props = characteristic.properties

            if uuid == ninebotWriteUUID {
                writeCharacteristic = characteristic
                log("锁定九号写特征: \(uuid)")
            } else if writeCharacteristic == nil &&
                        (props.contains(.write) || props.contains(.writeWithoutResponse)) {
                writeCharacteristic = characteristic
                log("备用可写特征: \(uuid)")
            }

            if uuid == ninebotNotifyUUID {
                notifyCharacteristic = characteristic
                peripheral.setNotifyValue(true, for: characteristic)
                log("锁定九号通知特征: \(uuid)")
            } else if props.contains(.notify) && uuid.contains("AE02") {
                peripheral.setNotifyValue(true, for: characteristic)
                log("遥测通知: \(uuid)")
            }

            if props.contains(.write) || props.contains(.writeWithoutResponse) {
                writableCount += 1
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error {
            log("通知错误: \(error.localizedDescription)")
            return
        }
        guard let data = characteristic.value else { return }

        let uuid = characteristic.uuid.uuidString.uppercased()
        if uuid == ninebotNotifyUUID {
            log("主通道收到: \(data.hexString)")
        } else {
            log("遥测/其他 \(uuid): \(data.hexString)")
        }
    }

    func sendHex(_ hex: String) {
        guard let peripheral = connectedPeripheral else {
            log("未连接")
            return
        }
        guard let characteristic = writeCharacteristic else {
            log("没有可用可写特征")
            return
        }
        guard let data = Data(hexString: hex) else {
            log("HEX 格式错误")
            return
        }

        let type: CBCharacteristicWriteType =
            characteristic.properties.contains(.write) ? .withResponse : .withoutResponse

        peripheral.writeValue(data, for: characteristic, type: type)
        log("发送到 \(characteristic.uuid.uuidString): \(data.hexString)")
    }

    func sendKnownSpeedHex() {
        sendHex("5AA5007057457776656E467A39")
    }

    private func log(_ message: String) {
        let line = "[\(Self.timeString())] \(message)"
        DispatchQueue.main.async {
            self.logs.insert(line, at: 0)
            if self.logs.count > 500 {
                self.logs.removeLast(self.logs.count - 500)
            }
        }
    }

    private static func timeString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date())
    }
}

struct ContentView: View {
    @StateObject private var ble = BLEManager()
    @State private var customHex = "5AA5007057457776656E467A39"

    var body: some View {
        NavigationView {
            VStack(spacing: 10) {
                HStack {
                    Button(ble.isScanning ? "停止扫描" : "开始扫描") {
                        if ble.isScanning {
                            ble.stopScan()
                        } else {
                            ble.startScan()
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    Spacer()

                    Text(ble.connectedName)
                        .font(.footnote)
                        .foregroundColor(.secondary)

                    if ble.connectedName != "未连接" {
                        Button("断开") {
                            ble.disconnect()
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.horizontal)

                List(ble.devices) { device in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                            Text(device.id.uuidString)
                                .font(.caption2)
                                .foregroundColor(.gray)
                        }
                        Spacer()
                        Text("\(device.rssi) dBm")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button("连接") {
                            ble.connect(device)
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(height: 220)

                VStack(alignment: .leading, spacing: 8) {
                    Text("HEX 指令")
                        .font(.headline)

                    TextField("HEX", text: $customHex)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                        .font(.system(.footnote, design: .monospaced))

                    HStack {
                        Button("发送已知解速码") {
                            ble.sendKnownSpeedHex()
                        }
                        .buttonStyle(.borderedProminent)

                        Button("发送自定义 HEX") {
                            ble.sendHex(customHex)
                        }
                        .buttonStyle(.bordered)
                    }

                    Text("当前版本已锁定九号主通道；原厂车仍需 Enc2 认证后指令才会生效。")
                        .font(.caption2)
                        .foregroundColor(.orange)
                }
                .padding(.horizontal)

                Divider()

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(ble.logs, id: \.self) { line in
                            Text(line)
                                .font(.system(.caption2, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal)
                }
            }
            .navigationTitle("M395C Tuner")
        }
    }
}

@main
struct M395CTunerApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
