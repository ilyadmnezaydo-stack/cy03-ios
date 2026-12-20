import Foundation
import CoreBluetooth
import UIKit

enum BLEState: Equatable {
    case off
    case ready
    case scanning
    case connecting
    case connected
}

final class GlassesBLE: NSObject, ObservableObject {
    @Published var state: BLEState = .off
    @Published var deviceName: String = ""
    @Published var battery: Int? = nil
    @Published var charging: Bool = false
    @Published var isRecording: Bool = false
    @Published var recordingSeconds: Int = 0
    @Published var isBusyPhoto: Bool = false
    @Published var previewImage: UIImage? = nil
    @Published var thumbCount: Int = 0
    @Published var supportsLive: Bool = false
    @Published var lastError: String? = nil
    @Published var wifiSSID: String? = nil
    @Published var firmware: String? = nil

    var onSSID: ((String) -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var cmdChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var fileChar: CBCharacteristic?
    private var notifyRequested = false
    private var fileRequested = false
    private var notifyOn = false
    private var fileOn = false
    private var cmdBuf: [UInt8] = []
    private var fileBuf: [UInt8] = []
    private var photoBuf: [UInt8] = []
    private var wantScan = true
    private var reconnectWork: DispatchWorkItem?
    private var writeQueue: [Data] = []
    private var writeBusy = false
    private var writeGen = 0
    private var batteryTimer: Timer?
    private var recordTimer: Timer?
    private var recordingStartedAt: Date?
    private var photoTimeout: DispatchWorkItem?

    // Stored-photo pull: TAKE_PHOTO 0x30 saves to the glasses gallery and the glasses
    // answer with a 0x42 count push (no BLE preview is pushed automatically). We then
    // pull the newest thumbnail by index via APP_PULL_PHOTO (0x36).
    private var awaitingStoredPhoto = false
    private var pullTimer: DispatchWorkItem?

    var connected: Bool { state == .connected }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: true])
    }

    deinit {
        batteryTimer?.invalidate()
        recordTimer?.invalidate()
        photoTimeout?.cancel()
        reconnectWork?.cancel()
    }

    // MARK: - Connection

    func startScan() {
        wantScan = true
        lastError = nil
        guard central.state == .poweredOn else {
            state = .off
            return
        }
        if state == .connected || state == .connecting { return }
        reconnectWork?.cancel()
        if let p = peripheral {
            central.cancelPeripheralConnection(p)
        }
        peripheral = nil
        cmdChar = nil
        notifyChar = nil
        fileChar = nil
        notifyRequested = false
        fileRequested = false
        notifyOn = false
        fileOn = false
        cmdBuf = []
        fileBuf = []
        awaitingStoredPhoto = false
        pullTimer?.cancel()
        state = .scanning
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.state == .scanning {
                self.central.stopScan()
                self.state = .ready
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: work)
    }

    func disconnect() {
        wantScan = false
        reconnectWork?.cancel()
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        state = .ready
    }

    private func scheduleReconnect() {
        guard wantScan else { return }
        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.state == .ready || self.state == .off {
                if self.central.state == .poweredOn { self.startScan() }
            }
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
    }

    // MARK: - Writes

    func send(_ cmd: UInt8, _ payload: [UInt8] = []) {
        guard let p = peripheral, p.state == .connected, cmdChar != nil else { return }
        writeQueue.append(Proto.frame(cmd, payload))
        pump()
    }

    private func pump() {
        guard !writeBusy, !writeQueue.isEmpty,
              let p = peripheral, let ch = cmdChar, p.state == .connected else { return }
        writeBusy = true
        let data = writeQueue.removeFirst()
        writeGen += 1
        let gen = writeGen
        p.writeValue(data, for: ch, type: .withResponse)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self = self else { return }
            if self.writeBusy && self.writeGen == gen {
                self.writeBusy = false
                self.pump()
            }
        }
    }

    // MARK: - Public controls

    func takePhoto() {
        guard connected else { return }
        isBusyPhoto = true
        awaitingStoredPhoto = true
        // 0x30 = stored photo (saved to the glasses gallery). 0x31 only streams a
        // 320x180 BLE preview and saves nothing, so the gallery stayed empty.
        send(Proto.Cmd.takePhoto, [0x30])
        armPhotoTimeout()
    }

    private func requestFreshThumbnail(newCount: Int) {
        pullTimer?.cancel()
        guard newCount > 0 else { return }
        let newest = UInt8(min(255, newCount - 1))
        // Protocol order: APP_PULL_THUMBNAIL_STATUS (0x37) tells the glasses which
        // thumbnail to arm, then APP_PULL_PHOTO (0x36) streams it on AA15.
        send(Proto.Cmd.pullThumbStatus, [newest])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self = self, self.isBusyPhoto else { return }
            self.send(Proto.Cmd.pullPhoto, [newest])
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            // Some firmwares index newest-first; fall back to index 0 if nothing came.
            if self.photoBuf.isEmpty && self.isBusyPhoto {
                self.send(Proto.Cmd.pullThumbStatus, [0x00])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self = self, self.isBusyPhoto else { return }
                    self.send(Proto.Cmd.pullPhoto, [0x00])
                }
            }
        }
        pullTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    func toggleRecording() {
        guard connected else { return }
        if isRecording {
            send(Proto.Cmd.stopRecord, [0x00])
        } else {
            send(Proto.Cmd.recordVideo, [0x00])
        }
    }

    private func armPhotoTimeout() {
        photoTimeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.isBusyPhoto = false
            self?.awaitingStoredPhoto = false
            self?.pullTimer?.cancel()
        }
        photoTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12.0, execute: work)
    }

    // MARK: - Timers

    private func startBatteryTimer() {
        batteryTimer?.invalidate()
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: true) { [weak self] _ in
            guard let self = self, self.state == .connected else { return }
            self.send(Proto.Cmd.battery, [0x00])
        }
    }

    private func stopTimers() {
        batteryTimer?.invalidate()
        batteryTimer = nil
        recordTimer?.invalidate()
        recordTimer = nil
        recordingStartedAt = nil
        photoTimeout?.cancel()
        photoTimeout = nil
    }

    private func recordingChanged() {
        if isRecording {
            recordingSeconds = 0
            recordingStartedAt = Date()
            recordTimer?.invalidate()
            recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let self = self, let t0 = self.recordingStartedAt else { return }
                self.recordingSeconds = Int(Date().timeIntervalSince(t0))
            }
        } else {
            recordTimer?.invalidate()
            recordTimer = nil
            recordingStartedAt = nil
        }
    }

    // MARK: - Ready

    private func becomeReady() {
        state = .connected
        lastError = nil
        startBatteryTimer()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self = self, self.state == .connected else { return }
            self.send(Proto.Cmd.battery, [0x00])
            self.send(Proto.Cmd.supportFunction, [])
            self.send(Proto.Cmd.deviceInfo, [])
            self.send(Proto.Cmd.pullThumbCount, [0x00])
        }
    }

    // MARK: - Incoming commands

    private func acceptSSID(_ s: String) {
        wifiSSID = s
        onSSID?(s)
    }

    private func handleCommand(_ f: Proto.Frame) {
        let p = f.payload
        switch f.cmd {
        case Proto.Cmd.battery:
            if p.count >= 3 {
                battery = Int(p[0] & 0x0F) * 10 + Int(p[1] & 0x0F)
                charging = p[2] == 1
            } else if p.count >= 1 {
                battery = Int(p[0])
            }
        case Proto.Cmd.batteryPush:
            if p.count >= 2 {
                charging = p[0] == 1
                battery = Int(p[1])
            }
        case Proto.Cmd.actionSync:
            let rec = p.count > 2 && p[2] == 1
            if rec != isRecording {
                isRecording = rec
                recordingChanged()
            }
        case Proto.Cmd.thumbCount:
            if p.count >= 2 {
                let newCount = Int(p[0]) << 8 | Int(p[1])
                let grew = newCount > thumbCount
                thumbCount = newCount
                if awaitingStoredPhoto && grew {
                    awaitingStoredPhoto = false
                    photoTimeout?.cancel()
                    requestFreshThumbnail(newCount: newCount)
                }
            }
        case Proto.Cmd.wifiInfo:
            if let s = Proto.ssidString(p) { acceptSSID(s) }
        case Proto.Cmd.supportFunction:
            if let last = p.last { supportsLive = (last & 1) == 1 }
        case Proto.Cmd.deviceInfo:
            if p.count >= 7 {
                firmware = "BT \(p[0]).\(p[1]).\(p[2]) · ISP \(p[3]).\(p[4]).\(p[5])"
            }
        case Proto.Cmd.takePhoto:
            // Busy indicator is armed in takePhoto(); the ack can arrive late (after
            // finishPhoto() cleared it) and must not re-arm the spinner.
            break
        case Proto.Cmd.recordVideo:
            if let v = p.first, v == 1, !isRecording {
                isRecording = true
                recordingChanged()
            }
        case Proto.Cmd.stopRecord:
            if isRecording {
                isRecording = false
                recordingChanged()
            }
        default:
            break
        }
    }

    // MARK: - Incoming file frames (thumbnail JPEG on AA15)

    private func handleFile(_ f: Proto.Frame) {
        switch f.cmd {
        case Proto.Cmd.photoStart:
            photoBuf = []
            photoBuf.reserveCapacity(8192)
        case Proto.Cmd.photoTrans:
            guard f.payload.count > 4 else { return }
            let off = Int(f.payload[0]) << 24 | Int(f.payload[1]) << 16 | Int(f.payload[2]) << 8 | Int(f.payload[3])
            let chunk = Array(f.payload[4...])
            guard off >= 0, off < 4_000_000, !chunk.isEmpty else { return }
            if photoBuf.count < off + chunk.count {
                photoBuf.append(contentsOf: [UInt8](repeating: 0, count: off + chunk.count - photoBuf.count))
            }
            photoBuf.replaceSubrange(off..<(off + chunk.count), with: chunk)
        case Proto.Cmd.photoEnd:
            finishPhoto()
        default:
            break
        }
    }

    private func finishPhoto() {
        defer { photoBuf = [] }
        guard !photoBuf.isEmpty else { return }
        var data = Data(photoBuf)
        while data.count > 2 && data.last == 0 { data.removeLast() }
        if let img = UIImage(data: data) {
            previewImage = img
            isBusyPhoto = false
            awaitingStoredPhoto = false
            photoTimeout?.cancel()
            pullTimer?.cancel()
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension GlassesBLE: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if state == .off { state = .ready }
            if wantScan && state != .connected && state != .connecting && state != .scanning {
                startScan()
            }
        case .poweredOff:
            state = .off
        case .unauthorized:
            state = .off
            lastError = "Нет разрешения на Bluetooth (Настройки → Очки CY03)"
        default:
            if state == .off { lastError = "Bluetooth недоступен" }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard state == .scanning else { return }
        let advName = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? ""
        let name = (peripheral.name ?? advName).uppercased()
        let advServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let match = name.hasPrefix("CY03") || name.contains("EYEVUE") || name.contains("STAR GLASSES")
            || advServices.contains(Proto.serviceUUID)
        guard match else { return }
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        deviceName = peripheral.name ?? advName
        state = .connecting
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        state = .connecting
        peripheral.discoverServices([Proto.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        state = .ready
        self.peripheral = nil
        scheduleReconnect()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        stopTimers()
        state = .ready
        self.peripheral = nil
        cmdChar = nil
        notifyChar = nil
        fileChar = nil
        notifyRequested = false
        fileRequested = false
        notifyOn = false
        fileOn = false
        cmdBuf = []
        fileBuf = []
        if isRecording { isRecording = false }
        recordingSeconds = 0
        scheduleReconnect()
    }
}

// MARK: - CBPeripheralDelegate

extension GlassesBLE: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let e = error {
            lastError = "Ошибка служб: \(e.localizedDescription)"
            return
        }
        guard let services = peripheral.services, !services.isEmpty else { return }
        for s in services {
            peripheral.discoverCharacteristics(nil, for: s)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard error == nil, let chars = service.characteristics else { return }
        for ch in chars {
            if ch.uuid == Proto.cmdUUID { cmdChar = ch }
            else if ch.uuid == Proto.notifyUUID { notifyChar = ch }
            else if ch.uuid == Proto.fileUUID { fileChar = ch }
        }
        if let n = notifyChar, !notifyRequested {
            notifyRequested = true
            peripheral.setNotifyValue(true, for: n)
        }
        if let f = fileChar, !fileRequested {
            fileRequested = true
            peripheral.setNotifyValue(true, for: f)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        if characteristic.uuid == Proto.notifyUUID {
            notifyOn = (error == nil && characteristic.isNotifying)
        }
        if characteristic.uuid == Proto.fileUUID {
            fileOn = (error == nil && characteristic.isNotifying)
        }
        if notifyOn && fileOn && state != .connected {
            becomeReady()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        writeBusy = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in self?.pump() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard let value = characteristic.value, !value.isEmpty else { return }
        if characteristic.uuid == Proto.notifyUUID {
            cmdBuf.append(contentsOf: value)
            let frames = Proto.parseCommandFrames(&cmdBuf)
            for f in frames { handleCommand(f) }
        } else if characteristic.uuid == Proto.fileUUID {
            fileBuf.append(contentsOf: value)
            let frames = Proto.parseFileFrames(&fileBuf)
            for f in frames { handleFile(f) }
        }
    }
}
