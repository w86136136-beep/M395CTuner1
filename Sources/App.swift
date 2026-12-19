import SwiftUI
import CoreBluetooth
import Foundation

// MARK: - 数据模型
struct CurrentPreset: Identifiable {
    let amp: Int
    let speed: String
    let param: UInt8

    var id: UInt8 { param }
    var isDefault: Bool { amp == 0 }
    var ampText: String { isDefault ? "默认" : "\(amp)A" }
    var detailText: String { isDefault ? "出厂默认状态" : "限制电流 \(amp)A" }
    var speedDisplay: String {
        speed == "—" ? "表显 —" : "表显 \(speed) km/h"
    }
}

enum VoltagePlatform: String, CaseIterable, Identifiable {
    case v48 = "48V"
    case v60 = "60V"
    case v72 = "72V"

    var id: String { rawValue }

    var voltage: Int {
        switch self {
        case .v48: return 48
        case .v60: return 60
        case .v72: return 72
        }
    }

    var platformByte: UInt8 {
        switch self {
        case .v48: return 0x01
        case .v60: return 0x02
        case .v72: return 0x03
        }
    }

    var accent: Color {
        switch self {
        case .v48: return Color(red: 0.12, green: 0.88, blue: 0.98)
        case .v60: return Color(red: 0.62, green: 0.48, blue: 1.00)
        case .v72: return Color(red: 1.00, green: 0.68, blue: 0.22)
        }
    }

    var gradient: LinearGradient {
        LinearGradient(
            colors: [accent, accent.opacity(0.55)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var presets: [CurrentPreset] {
        switch self {
        case .v48:
            return [
                CurrentPreset(amp: 50,  speed: "46", param: 0x01),
                CurrentPreset(amp: 60,  speed: "50", param: 0x02),
                CurrentPreset(amp: 70,  speed: "54", param: 0x03),
                CurrentPreset(amp: 80,  speed: "56", param: 0x04),
                CurrentPreset(amp: 90,  speed: "57", param: 0x05),
                CurrentPreset(amp: 100, speed: "57", param: 0x06),
                CurrentPreset(amp: 110, speed: "—",  param: 0x07),
                CurrentPreset(amp: 120, speed: "—",  param: 0x08),
                CurrentPreset(amp: 0,   speed: "57", param: 0x0F)
            ]
        case .v60:
            return [
                CurrentPreset(amp: 50,  speed: "58", param: 0x01),
                CurrentPreset(amp: 60,  speed: "62", param: 0x02),
                CurrentPreset(amp: 70,  speed: "67", param: 0x03),
                CurrentPreset(amp: 80,  speed: "70", param: 0x04),
                CurrentPreset(amp: 90,  speed: "71", param: 0x05),
                CurrentPreset(amp: 100, speed: "71", param: 0x06),
                CurrentPreset(amp: 110, speed: "—",  param: 0x07),
                CurrentPreset(amp: 120, speed: "—",  param: 0x08),
                CurrentPreset(amp: 0,   speed: "71", param: 0x0F)
            ]
        case .v72:
            return [
                CurrentPreset(amp: 50,  speed: "70", param: 0x01),
                CurrentPreset(amp: 60,  speed: "75", param: 0x02),
                CurrentPreset(amp: 70,  speed: "81", param: 0x03),
                CurrentPreset(amp: 80,  speed: "84", param: 0x04),
                CurrentPreset(amp: 90,  speed: "86", param: 0x05),
                CurrentPreset(amp: 100, speed: "86", param: 0x06),
                CurrentPreset(amp: 110, speed: "—",  param: 0x07),
                CurrentPreset(amp: 120, speed: "—",  param: 0x08),
                CurrentPreset(amp: 0,   speed: "86", param: 0x0F)
            ]
        }
    }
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

struct PendingCommand: Identifiable {
    let id = UUID()
    let platform: VoltagePlatform
    let preset: CurrentPreset
}

// MARK: - 蓝牙管理
final class BluetoothManager: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var isScanning = false
    @Published var isConnected = false
    @Published var devices: [DiscoveredDevice] = []
    @Published var writeChars: [WriteCharInfo] = []
    @Published var selectedCharID: String?
    @Published var useWithoutResponse = true
    @Published var logs: [String] = []
    @Published var statusText: String = "未连接"
    @Published var currentAmpText: String = "--"
    @Published var currentSpeedText: String = "--"

    private var central: CBCentralManager!
    private var connectedPeripheral: CBPeripheral?
    private var scanTimer: Timer?

    static let prefix: [UInt8] = [
        0x6A, 0xA5, 0x00, 0x70, 0x57,
        0x45, 0x77, 0x66, 0x5E
    ]
    static let suffix: [UInt8] = [0x39]

    private let allowedPrefixes = ["CFMOTO", "ZEEHO"]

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

    func buildCommand(platform: VoltagePlatform, preset: CurrentPreset) -> Data {
        Data(Self.prefix + [platform.platformByte, preset.param] + Self.suffix)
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
        log("开始扫描极核车辆...")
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
        let pName = peripheral.name ?? ""
        let name = !pName.isEmpty ? pName : advName
        let upperName = name.uppercased()

        guard allowedPrefixes.contains(where: { upperName.hasPrefix($0) }) else {
            return
        }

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
            log("发现极核车辆: \(name)  RSSI \(rssi)")
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        isConnected = true
        writeChars.removeAll()
        selectedCharID = nil
        statusText = "已连接"
        log("已连接: \(peripheral.name ?? "极核车辆")")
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
        currentSpeedText = "--"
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

    func send(platform: VoltagePlatform, preset: CurrentPreset) {
        guard let peripheral = connectedPeripheral,
              let selectedID = selectedCharID,
              let info = writeChars.first(where: { $0.id == selectedID }) else {
            log("请先连接并选择可写特征")
            return
        }

        let data = buildCommand(platform: platform, preset: preset)

        let type: CBCharacteristicWriteType
        if useWithoutResponse && info.canWriteWithoutResponse {
            type = .withoutResponse
        } else if info.canWriteWithResponse {
            type = .withResponse
        } else {
            type = .withoutResponse
        }

        peripheral.writeValue(data, for: info.characteristic, type: type)

        currentAmpText = preset.isDefault ? "默认" : "\(preset.amp)A"
        currentSpeedText = preset.speed == "—" ? "—" : "\(preset.speed) km/h"

        log("TX [\(platform.rawValue) · \(preset.ampText) · \(preset.speedDisplay)] \(hexString(data))")
    }
}

// MARK: - 主题
private enum Theme {
    static let bgTop = Color(red: 0.025, green: 0.035, blue: 0.06)
    static let bgMid = Color(red: 0.045, green: 0.06, blue: 0.11)
    static let card = Color.white.opacity(0.055)
    static let cardBorder = Color.white.opacity(0.09)
    static let cyan = Color(red: 0.0, green: 0.88, blue: 1.0)
    static let blue = Color(red: 0.12, green: 0.46, blue: 1.0)
    static let green = Color(red: 0.15, green: 0.90, blue: 0.55)
    static let orange = Color(red: 1.0, green: 0.58, blue: 0.15)
    static let red = Color(red: 1.0, green: 0.23, blue: 0.28)
}

// MARK: - 主框架
struct ContentView: View {
    @StateObject private var ble = BluetoothManager()

    var body: some View {
        TabView {
            TuneView(ble: ble)
                .tabItem {
                    Label("调参", systemImage: "bolt.fill")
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

// MARK: - 调参页
struct TuneView: View {
    @ObservedObject var ble: BluetoothManager
    @State private var selectedPlatform: VoltagePlatform = .v72
    @State private var pending: PendingCommand?
    @State private var showDevices = false

    var body: some View {
        ZStack {
            backgroundView

            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    headerBar
                    mainDashboard
                    devicePanel
                    platformSelector
                    presetSection
                    safetyFooter
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .blur(radius: pending != nil ? 3 : 0)
            .disabled(pending != nil)

            if let item = pending {
                Color.black.opacity(0.66)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.2)) {
                            pending = nil
                        }
                    }
                    .transition(.opacity)

                ConfirmWriteDialog(
                    item: item,
                    hex: ble.hexString(ble.buildCommand(platform: item.platform, preset: item.preset)),
                    onCancel: {
                        withAnimation(.easeOut(duration: 0.2)) {
                            pending = nil
                        }
                    },
                    onConfirm: {
                        ble.send(platform: item.platform, preset: item.preset)
                        withAnimation(.easeOut(duration: 0.2)) {
                            pending = nil
                        }
                    }
                )
                .padding(.horizontal, 22)
                .transition(.scale(scale: 0.92).combined(with: .opacity))
            }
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
                .fill(selectedPlatform.accent.opacity(0.14))
                .frame(width: 340, height: 340)
                .blur(radius: 100)
                .offset(x: -130, y: -250)
                .animation(.easeInOut(duration: 0.35), value: selectedPlatform)

            Circle()
                .fill(Theme.blue.opacity(0.10))
                .frame(width: 300, height: 300)
                .blur(radius: 100)
                .offset(x: 150, y: 280)
        }
    }

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.fill")
                        .foregroundColor(selectedPlatform.accent)
                        .font(.system(size: 19, weight: .bold))
                    Text("极核")
                        .font(.system(size: 28, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                }
                Text("多电压平台 · 蓝牙智能调参")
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
            .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 1))
        }
        .padding(.top, 4)
    }

    private var mainDashboard: some View {
        VStack(spacing: 16) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("当前电压平台")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(selectedPlatform.voltage)")
                            .font(.system(size: 44, weight: .black, design: .rounded))
                            .foregroundColor(selectedPlatform.accent)
                        Text("V")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .foregroundColor(selectedPlatform.accent.opacity(0.8))
                    }
                }

                Spacer()

                Rectangle()
                    .fill(Color.white.opacity(0.1))
                    .frame(width: 1, height: 58)

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Text("已写入限制电流")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                    Text(ble.currentAmpText)
                        .font(.system(size: 40, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                    Text(ble.currentSpeedText == "--" ? "表显 --" : "表显 \(ble.currentSpeedText)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(selectedPlatform.accent.opacity(0.9))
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
                        Text(ble.isScanning ? "正在扫描极核..." : "扫描极核车辆")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        LinearGradient(
                            colors: [selectedPlatform.accent, Theme.blue],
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
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(
                    LinearGradient(
                        colors: [selectedPlatform.accent.opacity(0.42), Color.white.opacity(0.06)],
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
                    Text("附近极核车辆")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white.opacity(0.75))
                    Spacer()
                    if ble.isScanning {
                        ProgressView().scaleEffect(0.8)
                    }
                }

                if ble.devices.isEmpty {
                    Text("正在搜索极核车辆，请靠近车辆后稍等...")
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
                                        Text(d.name)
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
                                        .foregroundColor(selectedPlatform.accent.opacity(0.85))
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

    private var platformSelector: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("电压平台切换")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white.opacity(0.85))
                Spacer()
                Text("48V / 60V / 72V")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.4))
            }

            HStack(spacing: 9) {
                ForEach(VoltagePlatform.allCases) { p in
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            selectedPlatform = p
                        }
                    } label: {
                        VStack(spacing: 2) {
                            Text(p.rawValue)
                                .font(.system(size: 17, weight: .heavy, design: .rounded))
                            Text("50–120A")
                                .font(.system(size: 9, weight: .semibold))
                                .opacity(0.65)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(
                            selectedPlatform == p
                                ? p.gradient
                                : LinearGradient(
                                    colors: [Color.white.opacity(0.07), Color.white.opacity(0.035)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                        )
                        .foregroundColor(selectedPlatform == p ? Color.black : Color.white.opacity(0.8))
                        .cornerRadius(13)
                        .overlay(
                            RoundedRectangle(cornerRadius: 13)
                                .stroke(
                                    selectedPlatform == p
                                        ? Color.white.opacity(0.25)
                                        : Color.white.opacity(0.08),
                                    lineWidth: 1
                                )
                        )
                        .shadow(
                            color: selectedPlatform == p ? p.accent.opacity(0.35) : Color.clear,
                            radius: 8,
                            y: 4
                        )
                    }
                }
            }
        }
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(selectedPlatform.rawValue) 电流与表显速度")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white.opacity(0.85))
                    Text("点击卡片写入 · 每个档位显示对应安数与表显车速")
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
                ForEach(selectedPlatform.presets) { p in
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                            pending = PendingCommand(platform: selectedPlatform, preset: p)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(selectedPlatform.rawValue)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.6))
                                Spacer()
                                Circle()
                                    .fill(cardAccent(p).opacity(0.9))
                                    .frame(width: 7, height: 7)
                            }

                            Text(p.ampText)
                                .font(.system(size: 25, weight: .black, design: .rounded))
                                .foregroundColor(.white)

                            Text(p.detailText)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.white.opacity(0.5))

                            HStack(spacing: 4) {
                                Image(systemName: "speedometer")
                                    .font(.system(size: 10, weight: .bold))
                                Text(p.speedDisplay)
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                            }
                            .foregroundColor(p.speed == "—" ? Color.white.opacity(0.45) : cardAccent(p))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.28))
                            .cornerRadius(7)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 16)
                                .fill(
                                    LinearGradient(
                                        colors: [cardAccent(p).opacity(0.18), Color.white.opacity(0.035)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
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
                .foregroundColor(Theme.orange.opacity(0.85))
                .font(.caption)
            Text("110A / 120A 为高电流档位且无表显数据，可能触发保护或断电，请谨慎使用。")
                .font(.caption2)
                .foregroundColor(.white.opacity(0.45))
        }
        .padding(.top, 4)
    }

    private func cardAccent(_ p: CurrentPreset) -> Color {
        if p.isDefault { return .gray }
        if p.amp >= 110 { return Theme.red }
        return selectedPlatform.accent
    }
}

// MARK: - 高级确认弹窗
private struct ConfirmWriteDialog: View {
    let item: PendingCommand
    let hex: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    private var accent: Color { item.platform.accent }

    var body: some View {
        VStack(spacing: 17) {
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(accent.opacity(0.18))
                        .frame(width: 54, height: 54)
                    Circle()
                        .stroke(accent.opacity(0.4), lineWidth: 1)
                        .frame(width: 54, height: 54)
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(accent)
                }
                Text("确认写入参数")
                    .font(.system(size: 20, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                Text("极核 · 蓝牙智能调参终端")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.48))
            }

            HStack(spacing: 9) {
                metricBox(title: "电压平台", value: item.platform.rawValue, tint: accent)
                metricBox(title: "限制电流", value: item.preset.ampText, tint: .white)
                metricBox(
                    title: "表显车速",
                    value: item.preset.speed == "—" ? "—" : "\(item.preset.speed) km/h",
                    tint: accent
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("蓝牙设置指令 (HEX)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white.opacity(0.45))
                Text(hex)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(accent)
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.45))
                    .cornerRadius(10)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(accent.opacity(0.25), lineWidth: 1)
                    )
            }

            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(item.preset.amp >= 110 ? Theme.red : Theme.orange)
                Text(
                    item.preset.amp >= 110
                    ? "高电流档位，可能导致保护或断电，请谨慎写入"
                    : "请确认车辆硬件与电池支持该参数"
                )
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.58))
                .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.04))
            .cornerRadius(10)

            HStack(spacing: 10) {
                Button(action: onCancel) {
                    Text("取消")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white.opacity(0.75))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.white.opacity(0.08))
                        .cornerRadius(13)
                        .overlay(
                            RoundedRectangle(cornerRadius: 13)
                                .stroke(Color.white.opacity(0.1), lineWidth: 1)
                        )
                }

                Button(action: onConfirm) {
                    Text("确认发送")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            LinearGradient(
                                colors: [accent, accent.opacity(0.75)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .cornerRadius(13)
                        .shadow(color: accent.opacity(0.35), radius: 8, y: 4)
                }
            }
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 26)
                .fill(Color(red: 0.07, green: 0.085, blue: 0.13))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26)
                .stroke(
                    LinearGradient(
                        colors: [accent.opacity(0.65), Color.white.opacity(0.1), Color.white.opacity(0.04)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.2
                )
        )
        .shadow(color: Color.black.opacity(0.6), radius: 24, x: 0, y: 12)
        .shadow(color: accent.opacity(0.16), radius: 18, x: 0, y: 0)
    }

    private func metricBox(title: String, value: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(0.45))
            Text(value)
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .foregroundColor(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.045))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.white.opacity(0.07), lineWidth: 1)
        )
    }
}

// MARK: - 设置页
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
                                ForEach(Array(ble.logs.prefix(50).enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(Theme.green.opacity(0.9))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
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

                    VStack(alignment: .leading, spacing: 8) {
                        Label("平台与指令说明", systemImage: "info.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white.opacity(0.75))

                        Text("仅搜索 CFMOTO / ZEEHO 前缀的极核车辆。\n支持 48V / 60V / 72V 三个电压平台，每个平台包含 50A～120A 及出厂默认状态。\n\n指令结构：固定前缀 6AA5007057457776656E + 平台字节（01/02/03）+ 电流参数字节 + 固定尾 39。")
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.48))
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