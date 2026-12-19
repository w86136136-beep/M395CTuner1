import SwiftUI
import CoreBluetooth
import Foundation

struct Preset: Identifiable {
    let id = UUID()
    let amp: Int
    let param: UInt8
    var title: String { amp == 0 ? "出厂默认" : "72V \(amp)A" }
    var subtitle: String { amp == 0 ? "恢复原始参数" : "限制电流 \(amp)A" }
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
    @Published var currentAmpText: String = "--"
    @Published var statusText: String = "未连接"

    private var central: CBCentralManager!
    private var connectedPeripheral: CBPeripheral?
    private var scanTimer: Timer?

    static let prefix: [UInt8] = [
        0x6A, 0xA5, 0x00, 0x70, 0x57,
        0x45, 0x77, 0x66, 0x5E, 0x03
    ]
    static let suffix: [UInt8] = [0x39]

    static let presets: [Preset] = [
        Preset(amp: 40, param: 0x09),
        Preset(amp: 45, param: 0x0A),
        Preset(amp: 50, param: 0x01),
        Preset(amp: 60, param: 0x02),
        Preset(amp: 70, param: 0x03),
        Preset(amp: 80, param: 0x04),
        Preset(amp: 90, param: 0x05),
        Preset(amp: 100, param: 0x06),
        Preset(amp: 110, param: 0x07),
        Preset(amp: 120, param: 0x08),
        Preset(amp: 0, param: 0x0F)
    ]

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func log(_ msg: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        let line = "[\(f.string(from: Date()))] \(msg)"
        logs.insert(line, at: 0)
        if logs.count > 120 { logs.removeLast() }
    }

    func clearLogs() {
        logs.removeAll()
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
            statusText = "蓝牙就绪"
            log("蓝牙已就绪")
        case .poweredOff:
            statusText = "蓝牙未开启"
            log("蓝牙未开启，请打开系统蓝牙")
        case .unauthorized:
            statusText = "未授权蓝牙"
            log("未授权蓝牙，请到系统设置允许")
        default:
            statusText = "不可用"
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
        statusText = "扫描中"
        log("开始扫描周围设备...")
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
        if !isConnected { statusText = "未连接" }
        log("扫描结束")
    }

    func connect(_ device: DiscoveredDevice) {
        stopScan()
        connectedPeripheral = device.peripheral
        device.peripheral.delegate = self
        statusText = "连接中"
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
        statusText = "已连接"
        log("已连接: \(peripheral.name ?? "极核设备")")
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
        statusText = "未连接"
        currentAmpText = "--"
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
                log("开启通知: \(c.uuid.uuidString)")
            }
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        if let value = characteristic.value {
            log("RX: \(hexString(value))")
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

    func sendPreset(_ preset: Preset) {
        guard let peripheral = connectedPeripheral,
              let selectedID = selectedCharID,
              let info = writeChars.first(where: { $0.id == selectedID }) else {
            log("请先连接并选择可写特征")
            return
        }

        let data = buildCommand(param: preset.param)
        let type: CBCharacteristicWriteType =
            (useWithoutResponse && info.canWriteWithoutResponse) ? .withoutResponse : .withResponse

        peripheral.writeValue(data, for: info.characteristic, type: type)
        currentAmpText = preset.amp == 0 ? "默认" : "\(preset.amp)A"
        log("TX [\(preset.title)] \(hexString(data))")
    }
}

// MARK: - 主题色
private enum Theme {
    static let bgTop = Color(red: 0.03, green: 0.04, blue: 0.07)
    static let bgMid = Color(red: 0.05, green: 0.07, blue: 0.12)
    static let card = Color.white.opacity(0.055)
    static let cardBorder = Color.white.opacity(0.09)
    static let cyan = Color(red: 0.0, green: 0.88, blue: 1.0)
    static let blue = Color(red: 0.10, green: 0.45, blue: 1.0)
    static let green = Color(red: 0.15, green: 0.90, blue: 0.55)
    static let orange = Color(red: 1.0, green: 0.58, blue: 0.15)
    static let red = Color(red: 1.0, green: 0.23, blue: 0.28)
}

// MARK: - 主框架（底部双页面：调参 / 设置）
struct ContentView: View {
    @StateObject private var ble = BluetoothManager()

    var body: some View {
        TabView {
            TuneView(ble: ble)
                .tabItem {
                    Label("调参", systemImage: "bolt.car.fill")
                }

            SettingsView(ble: ble)
                .tabItem {
                    Label("设置", systemImage: "gearshape.fill")
                }
        }
        .accentColor(Theme.cyan)
        .preferredColorScheme(.dark)
    }
}

// MARK: - 调参主页
struct TuneView: View {
    @ObservedObject var ble: BluetoothManager
    @State private var pending: Preset?
    @State private var showDevices = false

    var body: some View {
        ZStack {
            backgroundView

            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    headerBar
                    mainDashboard
                    devicePanel
                    presetSection
                    safetyFooter
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
        }
        .alert(item: $pending) { p in
            Alert(
                title: Text("确认写入参数"),
                message: Text(
                    "车型：极核\n电压平台：72V\n目标档位：\(p.title)\n指令：\(ble.hexString(ble.buildCommand(param: p.param)))\n\n请确认车辆支持该参数。"
                ),
                primaryButton: .default(Text("确认发送")) {
                    ble.sendPreset(p)
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
    }

    private var backgroundView: some View {
        ZStack {
            LinearGradient(
                colors: [Theme.bgTop, Theme.bgMid, Theme.bgTop],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            Circle()
                .fill(Theme.cyan.opacity(0.12))
                .frame(width: 320, height: 320)
                .blur(radius: 90)
                .offset(x: -120, y: -240)

            Circle()
                .fill(Theme.blue.opacity(0.12))
                .frame(width: 280, height: 280)
                .blur(radius: 90)
                .offset(x: 140, y: 260)
        }
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Image(systemName: "hexagon.fill")
                        .foregroundColor(Theme.cyan)
                        .font(.system(size: 20))
                    Text("极核")
                        .font(.system(size: 28, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                }
                Text("72V 智能蓝牙调参系统")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.48))
            }

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(ble.isConnected ? Theme.green : Theme.orange)
                    .frame(width: 7, height: 7)
                    .shadow(color: (ble.isConnected ? Theme.green : Theme.orange).opacity(0.8), radius: 4)
                Text(ble.statusText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.88))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.08))
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(Color.white.opacity(0.1), lineWidth: 1)
            )
        }
        .padding(.top, 4)
    }

    private var mainDashboard: some View {
        VStack(spacing: 16) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("电压平台")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("72")
                            .font(.system(size: 44, weight: .black, design: .rounded))
                            .foregroundColor(Theme.cyan)
                        Text("V")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .foregroundColor(Theme.cyan.opacity(0.8))
                    }
                }

                Spacer()

                Rectangle()
                    .fill(Color.white.opacity(0.1))
                    .frame(width: 1, height: 54)

                Spacer()

                VStack(alignment: .trailing, spacing: 6) {
                    Text("当前限制电流")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                    Text(ble.currentAmpText)
                        .font(.system(size: 42, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                }
            }
            .padding(.horizontal, 4)

            HStack(spacing: 10) {
                Button {
                    if ble.isScanning {
                        ble.stopScan()
                    } else {
                        ble.startScan()
                        showDevices = true
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: ble.isScanning ? "dot.radiowaves.left.and.right" : "magnifyingglass")
                        Text(ble.isScanning ? "正在扫描..." : "扫描连接")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        LinearGradient(
                            colors: [Theme.cyan, Theme.blue],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .foregroundColor(.black)
                    .cornerRadius(13)
                }
                .disabled(ble.isScanning)

                if ble.isConnected {
                    Button {
                        ble.disconnect()
                    } label: {
                        Text("断开")
                            .fontWeight(.semibold)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 13)
                            .background(Theme.red.opacity(0.22))
                            .foregroundColor(Theme.red)
                            .cornerRadius(13)
                            .overlay(
                                RoundedRectangle(cornerRadius: 13)
                                    .stroke(Theme.red.opacity(0.4), lineWidth: 1)
                            )
                    }
                }
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 24)
                .fill(Theme.card)
                .background(
                    RoundedRectangle(cornerRadius: 24)
                        .fill(Color.black.opacity(0.25))
                        .blur(radius: 10)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(
                    LinearGradient(
                        colors: [Theme.cyan.opacity(0.35), Color.white.opacity(0.06)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
    }

    @ViewBuilder
    private var devicePanel: some View {
        if !ble.isConnected && showDevices {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("附近设备")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white.opacity(0.75))
                    Spacer()
                    if ble.isScanning {
                        ProgressView()
                            .scaleEffect(0.8)
                    }
                }

                if ble.devices.isEmpty {
                    Text("未发现设备，请靠近车辆后重新扫描")
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.45))
                        .padding(.vertical, 8)
                } else {
                    VStack(spacing: 8) {
                        ForEach(ble.devices) { d in
                            Button {
                                ble.connect(d)
                                showDevices = false
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(d.name.isEmpty ? "未知设备" : d.name)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundColor(.white)
                                        Text(d.id.uuidString)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(.white.opacity(0.38))
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text("\(d.rssi) dBm")
                                        .font(.caption2)
                                        .foregroundColor(Theme.cyan.opacity(0.85))
                                }
                                .padding(12)
                                .background(Color.white.opacity(0.05))
                                .cornerRadius(13)
                            }
                        }
                    }
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 18).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.cardBorder, lineWidth: 1))
        }
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("72V 限流档位集合")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white.opacity(0.85))
                    Text("电压平台固定 72V · 点击卡片写入")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.42))
                }
                Spacer()
                Text(ble.isConnected ? "已就绪" : "未连接")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(ble.isConnected ? Theme.green : Theme.orange)
            }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 11), GridItem(.flexible(), spacing: 11)],
                spacing: 11
            ) {
                ForEach(BluetoothManager.presets) { p in
                    Button {
                        pending = p
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(p.amp == 0 ? "DEFAULT" : "72V")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.65))
                                Spacer()
                                Circle()
                                    .fill(cardAccent(p).opacity(0.9))
                                    .frame(width: 7, height: 7)
                            }

                            Text(p.amp == 0 ? "出厂默认" : "\(p.amp)A")
                                .font(.system(size: 24, weight: .black, design: .rounded))
                                .foregroundColor(.white)

                            Text(p.amp == 0 ? "恢复原始状态" : "限制电流 \(p.amp)A")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.white.opacity(0.55))
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 16)
                                .fill(cardGradient(p))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(cardAccent(p).opacity(0.32), lineWidth: 1)
                        )
                    }
                    .disabled(!ble.isConnected)
                    .opacity(ble.isConnected ? 1.0 : 0.42)
                }
            }
        }
    }

    private var safetyFooter: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(Theme.orange.opacity(0.8))
                .font(.caption)
            Text("大电流参数可能影响控制器与电池安全，请确认车辆硬件支持后再写入。")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.42))
        }
        .padding(.top, 4)
    }

    private func cardAccent(_ p: Preset) -> Color {
        if p.amp == 0 { return .gray }
        if p.amp >= 110 { return Theme.red }
        if p.amp >= 90 { return Theme.orange }
        return Theme.cyan
    }

    private func cardGradient(_ p: Preset) -> LinearGradient {
        let base = cardAccent(p)
        return LinearGradient(
            colors: [
                base.opacity(0.18),
                Color.white.opacity(0.04)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

// MARK: - 设置页（包含日志、高级蓝牙选项）
struct SettingsView: View {
    @ObservedObject var ble: BluetoothManager

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Theme.bgTop, Theme.bgMid, Theme.bgTop],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    Text("设置")
                        .font(.system(size: 28, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                        .padding(.top, 6)

                    // 蓝牙高级设置
                    VStack(alignment: .leading, spacing: 12) {
                        Label("蓝牙连接参数", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(Theme.cyan)

                        Toggle(isOn: $ble.useWithoutResponse) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("无应答写入 (Without Response)")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.white)
                                Text("若写入不生效，可关闭此项改用带应答写入")
                                    .font(.caption2)
                                    .foregroundColor(.white.opacity(0.45))
                            }
                        }
                        .toggleStyle(SwitchToggleStyle(tint: Theme.cyan))

                        if ble.isConnected && !ble.writeChars.isEmpty {
                            Divider().background(Color.white.opacity(0.1))

                            VStack(alignment: .leading, spacing: 6) {
                                Text("写入特征选择")
                                    .font(.caption)
                                    .foregroundColor(.white.opacity(0.55))

                                Picker("写入特征", selection: $ble.selectedCharID) {
                                    ForEach(ble.writeChars) { c in
                                        Text(c.charUUID).tag(Optional(c.id))
                                    }
                                }
                                .pickerStyle(.menu)
                                .accentColor(Theme.cyan)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.cardBorder, lineWidth: 1))

                    // 运行日志
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("运行日志", systemImage: "terminal.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(Theme.cyan)
                            Spacer()
                            Button("清空") {
                                ble.clearLogs()
                            }
                            .font(.caption)
                            .foregroundColor(Theme.red.opacity(0.9))
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            if ble.logs.isEmpty {
                                Text("暂无日志记录")
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.32))
                            } else {
                                ForEach(Array(ble.logs.prefix(40).enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(Theme.green.opacity(0.9))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
                        .background(Color.black.opacity(0.55))
                        .cornerRadius(12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(Theme.green.opacity(0.18), lineWidth: 1)
                        )
                    }
                    .padding(16)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.cardBorder, lineWidth: 1))

                    // 说明
                    VStack(alignment: .leading, spacing: 8) {
                        Label("协议说明", systemImage: "info.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white.opacity(0.7))
                        Text("72V 平台固定前缀 6AA5007057457776656E03，帧尾 39，中间参数字节对应 40A～120A 及出厂默认。")
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.45))
                            .lineSpacing(3)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.cardBorder, lineWidth: 1))
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 30)
            }
        }
    }
}

@main
struct CoreTunerApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}