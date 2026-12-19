import SwiftUI
import CoreBluetooth
import Foundation

struct Preset: Identifiable {
    let id = UUID()
    let label: String
    let param: UInt8
}

struct DiscoveredDevice: Identifiable {
    let id: UUID
    let peripheral: CBPeripheral
    var name: String
    var rssi: Int
}

struct WriteCharInfo: Identifiable {
    let id: String
    let characteristic: CBCharacteristic
    let serviceUUID: String
    let charUUID: String
    let canWriteWithResponse: Bool
    let canWriteWithoutResponse: Bool
}

final class BluetoothManager: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var isScanning = false
    @Published var isConnected = false
    @Published var devices: [DiscoveredDevice] = []
    @Published var writeChars: [WriteCharInfo] = []
    @Published var selectedCharID: String?
    @Published var useWithoutResponse = true
    @Published var logs: [String] = []

    private var central: CBCentralManager!
    private var connectedPeripheral: CBPeripheral?
    private var scanTimer: Timer?

    static let prefix: [UInt8] = [
        0x6A, 0xA5, 0x00, 0x70, 0x57,
        0x45, 0x77, 0x66, 0x5E, 0x03
    ]
    static let suffix: [UInt8] = [0x39]

    static let presets: [Preset] = [
        Preset(label: "40A", param: 0x09),
        Preset(label: "45A", param: 0x0A),
        Preset(label: "50A", param: 0x01),
        Preset(label: "60A", param: 0x02),
        Preset(label: "70A", param: 0x03),
        Preset(label: "80A", param: 0x04),
        Preset(label: "90A", param: 0x05),
        Preset(label: "100A", param: 0x06),
        Preset(label: "110A", param: 0x07),
        Preset(label: "120A", param: 0x08),
        Preset(label: "出厂默认", param: 0x0F)
    ]

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func log(_ msg: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        logs.insert("[\(f.string(from: Date()))] \(msg)", at: 0)
    }

    func hexString(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined()
    }

    func buildCommand(param: UInt8) -> Data {
        Data(Self.prefix + [param] + Self.suffix)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            log("蓝牙已就绪")
        case .poweredOff:
            log("蓝牙未开启，请打开系统蓝牙")
        case .unauthorized:
            log("未授权蓝牙，请到设置允许")
        default:
            log("蓝牙状态: \(central.state.rawValue)")
        }
    }

    func startScan() {
        guard central.state == .poweredOn else {
            log("蓝牙不可用")
            return
        }
        devices.removeAll()
        isScanning = true
        log("开始扫描 10 秒...")
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false
        ])

        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            self?.stopScan()
        }
    }

    func stopScan() {
        central.stopScan()
        isScanning = false
        log("扫描结束")
    }

    func connect(_ device: DiscoveredDevice) {
        stopScan()
        connectedPeripheral = device.peripheral
        device.peripheral.delegate = self
        log("正在连接: \(device.name)")
        central.connect(device.peripheral, options: nil)
    }

    func disconnect() {
        if let p = connectedPeripheral {
            central.cancelPeripheralConnection(p)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard peripheral.identifier != connectedPeripheral?.identifier else { return }

        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        let name = peripheral.name ?? advName
        let rssi = RSSI.intValue

        if let idx = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
            devices[idx].rssi = rssi
            if devices[idx].name.isEmpty { devices[idx].name = name }
        } else {
            devices.append(
                DiscoveredDevice(
                    id: peripheral.identifier,
                    peripheral: peripheral,
                    name: name,
                    rssi: rssi
                )
            )
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        isConnected = true
        writeChars.removeAll()
        selectedCharID = nil
        log("已连接: \(peripheral.name ?? peripheral.identifier.uuidString)")
        peripheral.discoverServices(nil)
    }

    func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        isConnected = false
        connectedPeripheral = nil
        writeChars.removeAll()
        selectedCharID = nil
        log("已断开连接")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error {
            log("服务发现失败: \(error.localizedDescription)")
            return
        }
        peripheral.services?.forEach { service in
            log("Service: \(service.uuid.uuidString)")
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        if let error = error {
            log("特征发现失败: \(error.localizedDescription)")
            return
        }
        guard let chars = service.characteristics else { return }

        for c in chars {
            let canWrite = c.properties.contains(.write) || c.properties.contains(.writeWithoutResponse)
            if canWrite {
                let info = WriteCharInfo(
                    id: "\(service.uuid.uuidString)-\(c.uuid.uuidString)-\(writeChars.count)",
                    characteristic: c,
                    serviceUUID: service.uuid.uuidString,
                    charUUID: c.uuid.uuidString,
                    canWriteWithResponse: c.properties.contains(.write),
                    canWriteWithoutResponse: c.properties.contains(.writeWithoutResponse)
                )
                writeChars.append(info)
                if selectedCharID == nil {
                    selectedCharID = info.id
                }
                log("可写特征: \(c.uuid.uuidString)")
            }

            if c.properties.contains(.notify) || c.properties.contains(.indicate) {
                peripheral.setNotifyValue(true, for: c)
                log("已开启通知: \(c.uuid.uuidString)")
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let value = characteristic.value {
            log("RX \(characteristic.uuid.uuidString): \(hexString(value))")
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let error = error {
            log("写入失败: \(error.localizedDescription)")
        } else {
            log("写入应答成功")
        }
    }

    func sendPreset(label: String, param: UInt8) {
        guard let peripheral = connectedPeripheral,
              let selectedID = selectedCharID,
              let info = writeChars.first(where: { $0.id == selectedID }) else {
            log("请先连接并选择可写特征")
            return
        }

        let data = buildCommand(param: param)
        let type: CBCharacteristicWriteType =
            (useWithoutResponse && info.canWriteWithoutResponse) ? .withoutResponse : .withResponse

        peripheral.writeValue(data, for: info.characteristic, type: type)
        log("TX [\(label)] \(hexString(data)) \(type == .withoutResponse ? "无应答" : "带应答")")
    }
}

struct ContentView: View {
    @StateObject private var ble = BluetoothManager()
    @State private var pending: Preset?

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("连接")) {
                    HStack {
                        Button(ble.isScanning ? "扫描中..." : "扫描蓝牙") {
                            ble.startScan()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(ble.isScanning)

                        Spacer()

                        if ble.isConnected {
                            Button("断开") {
                                ble.disconnect()
                            }
                            .foregroundColor(.red)
                        }
                    }

                    Toggle("无应答写入 (Without Response)", isOn: $ble.useWithoutResponse)

                    Text(ble.isConnected ? "状态：已连接" : "状态：未连接")
                        .foregroundColor(ble.isConnected ? .green : .secondary)
                }

                if !ble.isConnected && !ble.devices.isEmpty {
                    Section(header: Text("附近设备")) {
                        ForEach(ble.devices) { d in
                            Button {
                                ble.connect(d)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(d.name.isEmpty ? d.id.uuidString : d.name)
                                        .font(.headline)
                                        .foregroundColor(.primary)
                                    Text("\(d.id.uuidString)  RSSI \(d.rssi)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                    }
                }

                if ble.isConnected && !ble.writeChars.isEmpty {
                    Section(header: Text("写入特征")) {
                        Picker("选择特征", selection: $ble.selectedCharID) {
                            ForEach(ble.writeChars) { c in
                                Text(c.charUUID).tag(Optional(c.id))
                            }
                        }
                    }
                }

                if ble.isConnected {
                    Section(header: Text("72V 电压平台 · 限制电流")) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))], spacing: 10) {
                            ForEach(BluetoothManager.presets) { p in
                                Button(p.label) {
                                    pending = p
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(buttonColor(p.label))
                                .foregroundColor(.white)
                                .cornerRadius(8)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section(header: Text("日志")) {
                    if ble.logs.isEmpty {
                        Text("暂无日志").foregroundColor(.secondary)
                    } else {
                        ForEach(Array(ble.logs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(.green)
                        }
                    }
                }
            }
            .navigationTitle("M395C Tuner")
            .alert(item: $pending) { p in
                Alert(
                    title: Text("确认发送"),
                    message: Text(
                        "档位：\(p.label)\n指令：\(ble.hexString(ble.buildCommand(param: p.param)))\n\n请确认车辆支持该参数。"
                    ),
                    primaryButton: .default(Text("发送")) {
                        ble.sendPreset(label: p.label, param: p.param)
                    },
                    secondaryButton: .cancel(Text("取消"))
                )
            }
        }
        .navigationViewStyle(.stack)
    }

    private func buttonColor(_ label: String) -> Color {
        if label == "出厂默认" { return .gray }
        if label == "110A" || label == "120A" { return .red }
        return .blue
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