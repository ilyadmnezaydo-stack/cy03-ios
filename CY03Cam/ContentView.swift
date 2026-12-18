import SwiftUI
import UIKit

extension Color {
    static let bg = Color(red: 0.043, green: 0.047, blue: 0.055)
    static let card = Color(red: 0.094, green: 0.102, blue: 0.122)
    static let card2 = Color(red: 0.14, green: 0.15, blue: 0.18)
    static let accent = Color(red: 1.0, green: 0.80, blue: 0.0)
    static let good = Color(red: 0.20, green: 0.85, blue: 0.45)
    static let bad = Color(red: 0.95, green: 0.30, blue: 0.28)
    static let muted = Color(red: 0.55, green: 0.58, blue: 0.63)
}

struct CardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(Color.card)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

extension View {
    func card() -> some View { modifier(CardModifier()) }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView {
            CameraTab()
                .tabItem { Label("Камера", systemImage: "camera.fill") }
            PreviewTab()
                .tabItem { Label("Превью", systemImage: "play.rectangle.fill") }
            GalleryTab()
                .tabItem { Label("Галерея", systemImage: "photo.on.rectangle.angled") }
        }
        .tint(Color.accent)
    }
}

// MARK: - Connection pill

struct ConnectionPill: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(dotColor).frame(width: 8, height: 8)
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
            if model.ble.state == .ready || model.ble.state == .off {
                Button("Найти") { model.ble.startScan() }
                    .font(.system(size: 12, weight: .bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.accent)
                    .foregroundColor(.black)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.card)
        .clipShape(Capsule())
    }

    private var label: String {
        switch model.ble.state {
        case .connected:
            return model.ble.deviceName.isEmpty ? "Очки на связи" : model.ble.deviceName
        case .scanning:
            return "Поиск очков…"
        case .connecting:
            return "Подключение…"
        case .ready:
            return "Нет связи"
        case .off:
            return "Bluetooth выключен"
        }
    }

    private var dotColor: Color {
        switch model.ble.state {
        case .connected: return .good
        case .scanning, .connecting: return .accent
        default: return .bad
        }
    }
}

// MARK: - Camera tab

struct CameraTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let ble = model.ble
        ZStack {
            Color.bg.ignoresSafeArea()
            VStack(spacing: 14) {
                HStack(spacing: 10) {
                    ConnectionPill()
                    Spacer()
                    if let b = ble.battery {
                        HStack(spacing: 5) {
                            Image(systemName: batteryIcon(b))
                            Text("\(b)%")
                                .font(.system(size: 15, weight: .semibold, design: .rounded))
                            if ble.charging {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 12))
                                    .foregroundColor(.accent)
                            }
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.card)
                        .clipShape(Capsule())
                    }
                }

                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color.black)
                    if let img = ble.previewImage {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "camera.viewfinder")
                                .font(.system(size: 44, weight: .light))
                                .foregroundColor(Color(white: 0.28))
                            Text(ble.connected ? "Нажмите «Фото» - здесь появится миниатюра" : "Очки не подключены")
                                .font(.system(size: 13))
                                .foregroundColor(.muted)
                                .multilineTextAlignment(.center)
                        }
                        .padding(24)
                    }
                    if ble.isBusyPhoto {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.black.opacity(0.5))
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.3)
                    }
                    if ble.isRecording {
                        VStack {
                            HStack {
                                HStack(spacing: 6) {
                                    Circle().fill(Color.bad).frame(width: 8, height: 8)
                                    Text("ЗАПИСЬ \(timeText(ble.recordingSeconds))")
                                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                                        .foregroundColor(.white)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.black.opacity(0.65))
                                .clipShape(Capsule())
                                Spacer()
                            }
                            Spacer()
                        }
                        .padding(12)
                    }
                }
                .aspectRatio(4.0 / 3.0, contentMode: .fit)

                Text("Миниатюра приходит по Bluetooth. Снимок сохраняется на очках - полные фото и видео во вкладке «Галерея».")
                    .font(.system(size: 12))
                    .foregroundColor(.muted)
                    .multilineTextAlignment(.center)

                Spacer(minLength: 4)

                HStack(spacing: 44) {
                    VStack(spacing: 8) {
                        Button {
                            ble.takePhoto()
                        } label: {
                            ZStack {
                                Circle()
                                    .stroke(Color.white.opacity(0.9), lineWidth: 4)
                                    .frame(width: 78, height: 78)
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 62, height: 62)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!ble.connected)
                        .opacity(ble.connected ? 1 : 0.35)
                        Text("Фото")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white)
                    }

                    VStack(spacing: 8) {
                        Button {
                            ble.toggleRecording()
                        } label: {
                            ZStack {
                                Circle()
                                    .stroke(Color.white.opacity(0.25), lineWidth: 4)
                                    .frame(width: 78, height: 78)
                                if ble.isRecording {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(Color.bad)
                                        .frame(width: 30, height: 30)
                                } else {
                                    Circle()
                                        .fill(Color.bad)
                                        .frame(width: 56, height: 56)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(!ble.connected)
                        .opacity(ble.connected ? 1 : 0.35)
                        Text(ble.isRecording ? "Стоп" : "Видео")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(.white)
                    }
                }
                .padding(.bottom, 6)

                if let err = ble.lastError, ble.connected == false {
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundColor(.bad)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }

    private func batteryIcon(_ pct: Int) -> String {
        switch pct {
        case 90...: return "battery.100"
        case 65..<90: return "battery.75"
        case 40..<65: return "battery.50"
        case 20..<40: return "battery.25"
        default: return "battery.0"
        }
    }

    private func timeText(_ s: Int) -> String {
        String(format: "%02d:%02d", s / 60, s % 60)
    }
}

// MARK: - Preview tab

struct PreviewTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            Color.bg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.black)
                        PlayerLayerView(layer: model.rtsp.displayLayer)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        overlay
                    }
                    .aspectRatio(4.0 / 3.0, contentMode: .fit)
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(Color.white.opacity(0.06), lineWidth: 1)
                    )

                    controls

                    if case .waitWifi(let ssid) = model.previewPhase {
                        WifiJoinCard(
                            ssid: ssid,
                            title: "Wi-Fi очков для предпросмотра",
                            hint: "Подключите iPhone к этой сети в Настройках Wi-Fi - поток запустится сам."
                        )
                    }

                    if case .failed(let msg) = model.previewPhase {
                        Text(msg)
                            .font(.system(size: 13))
                            .foregroundColor(.bad)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                    }

                    Text("Поток идёт с камеры очков по RTSP через их Wi-Fi (до 800×600, ~25 к/с). Пока телефон в сети очков, интернета на нём нет.")
                        .font(.system(size: 12))
                        .foregroundColor(.muted)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 20)
            }
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch model.rtsp.state {
        case .playing:
            VStack {
                HStack {
                    HStack(spacing: 6) {
                        Circle().fill(Color.good).frame(width: 7, height: 7)
                        Text(model.rtsp.fps > 0 ? "\(model.rtsp.streamInfo) · \(model.rtsp.fps) к/с" : model.rtsp.streamInfo)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.55))
                    .clipShape(Capsule())
                    Spacer()
                }
                Spacer()
            }
            .padding(10)
        case .connecting:
            VStack(spacing: 12) {
                ProgressView().tint(.white)
                Text(model.previewPhase == .idle ? "Подключение к потоку…" : "Ждём Wi-Fi очков…")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.8))
                if case .waitWifi(let ssid) = model.previewPhase {
                    Text(ssid)
                        .font(.system(size: 17, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                } else if model.previewPhase == .askingSSID {
                    Text("Очки включают Wi-Fi…")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.6))
                }
            }
            .padding(20)
        case .failed(let msg):
            VStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 30))
                    .foregroundColor(.bad)
                Text(msg)
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
            }
            .padding(24)
        case .idle:
            VStack(spacing: 10) {
                Image(systemName: "video.fill")
                    .font(.system(size: 36, weight: .light))
                    .foregroundColor(Color(white: 0.28))
                Text("Предпросмотр выключен")
                    .font(.system(size: 13))
                    .foregroundColor(.muted)
            }
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch model.previewPhase {
        case .idle:
            VStack(spacing: 8) {
                Button {
                    model.startPreview()
                } label: {
                    Label("Запустить предпросмотр", systemImage: "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.accent)
                        .foregroundColor(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .disabled(!model.ble.connected)
                .opacity(model.ble.connected ? 1 : 0.4)
                if !model.ble.connected {
                    Text("Подключите очки на вкладке «Камера»")
                        .font(.system(size: 12))
                        .foregroundColor(.muted)
                }
            }
        case .askingSSID, .waitWifi:
            VStack(spacing: 10) {
                if case .failed = model.rtsp.state {
                    Button {
                        model.retryPreview()
                    } label: {
                        Text("Подключиться к потоку снова")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Color.accent)
                            .foregroundColor(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                Button {
                    model.stopPreview()
                } label: {
                    Text("Остановить")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.card2)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        case .failed:
            HStack(spacing: 10) {
                Button {
                    model.startPreview()
                } label: {
                    Text("Повторить")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.accent)
                        .foregroundColor(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                Button {
                    model.stopPreview()
                } label: {
                    Text("Закрыть")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.card2)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
    }
}

// MARK: - Wi-Fi card

struct WifiJoinCard: View {
    let ssid: String
    let title: String
    let hint: String
    @State private var copiedSSID = false
    @State private var copiedPass = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.muted)
                .kerning(0.6)
            HStack(spacing: 10) {
                Image(systemName: "wifi").foregroundColor(.accent)
                Text(ssid)
                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .textSelection(.enabled)
                Spacer()
                Button {
                    UIPasteboard.general.string = ssid
                    copiedSSID = true
                } label: {
                    Image(systemName: copiedSSID ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 14))
                        .foregroundColor(.accent)
                }
            }
            HStack(spacing: 8) {
                Text("Пароль")
                    .font(.system(size: 13))
                    .foregroundColor(.muted)
                Text("12345678")
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white)
                Spacer()
                Button(copiedPass ? "Скопировано" : "Скопировать") {
                    UIPasteboard.general.string = "12345678"
                    copiedPass = true
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.accent)
            }
            Button(action: openWifiSettings) {
                Label("Открыть Настройки Wi-Fi", systemImage: "arrow.up.right.square")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(Color.card2)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            Text(hint)
                .font(.system(size: 12))
                .foregroundColor(.muted)
        }
        .card()
    }

    private func openWifiSettings() {
        if let url = URL(string: "App-Prefs:root=WIFI"), UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
            return
        }
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - Gallery tab

struct GalleryTab: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let wifi = model.wifi
        let ble = model.ble
        ZStack {
            Color.bg.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Wi-Fi очков")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.muted)
                            .kerning(0.6)

                        if let ssid = ble.wifiSSID {
                            HStack(spacing: 8) {
                                Image(systemName: "wifi").foregroundColor(.accent)
                                Text(ssid)
                                    .font(.system(size: 17, weight: .bold, design: .monospaced))
                                    .foregroundColor(.white)
                                Spacer()
                                Button("Скопировать") { UIPasteboard.general.string = ssid }
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.accent)
                            }
                            HStack(spacing: 8) {
                                Text("Пароль 12345678")
                                    .font(.system(size: 13, design: .monospaced))
                                    .foregroundColor(.muted)
                                Button("Скопировать") { UIPasteboard.general.string = "12345678" }
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.accent)
                            }
                            HStack(spacing: 10) {
                                Button(action: openWifiSettings) {
                                    Text("Настройки Wi-Fi")
                                        .font(.system(size: 14, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(Color.card2)
                                        .foregroundColor(.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                Button {
                                    wifi.refreshList()
                                } label: {
                                    Text("Обновить список")
                                        .font(.system(size: 14, weight: .semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(Color.accent)
                                        .foregroundColor(.black)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .disabled(wifi.busy)
                            }
                            Button {
                                model.stopGalleryWifi()
                            } label: {
                                Text("Выйти из Wi-Fi очков")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.bad)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                        } else {
                            Button {
                                model.startGalleryWifi()
                            } label: {
                                Label("Открыть Wi-Fi очков", systemImage: "wifi")
                                    .font(.system(size: 15, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 13)
                                    .background(Color.accent)
                                    .foregroundColor(.black)
                                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .disabled(!ble.connected)
                            .opacity(ble.connected ? 1 : 0.4)
                            Text(ble.connected
                                 ? "Очки поднимут Wi-Fi, приложение покажет имя сети и пароль. Подключитесь к нему и обновите список."
                                 : "Сначала подключите очки на вкладке «Камера».")
                                .font(.system(size: 12))
                                .foregroundColor(.muted)
                        }

                        if !wifi.status.isEmpty {
                            Text(wifi.status)
                                .font(.system(size: 12))
                                .foregroundColor(.muted)
                        }
                        if !wifi.rawInfo.isEmpty {
                            Text(wifi.rawInfo)
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(.muted)
                                .textSelection(.enabled)
                        }
                        if ble.wifiSSID != nil {
                            Text("Счётчик миниатюр BLE: \(ble.thumbCount)")
                                .font(.system(size: 11))
                                .foregroundColor(.muted)
                        }
                    }
                    .card()

                    if ble.wifiSSID != nil {
                        let files = wifi.files.filter { $0.isPhoto || $0.isVideo }
                        let photosLeft = files.filter { $0.isPhoto && !wifi.saved.contains($0.name) }
                        if !files.isEmpty {
                            HStack {
                                Text("На очках: \(files.count)")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                                Spacer()
                                if !photosLeft.isEmpty {
                                    Button {
                                        wifi.saveAllPhotos()
                                    } label: {
                                        Text("Сохранить все фото (\(photosLeft.count))")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(.accent)
                                    }
                                }
                            }
                            .padding(.horizontal, 4)
                            ForEach(files) { f in
                                MediaRow(file: f)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
        }
    }

    private func openWifiSettings() {
        if let url = URL(string: "App-Prefs:root=WIFI"), UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
            return
        }
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

struct MediaRow: View {
    @EnvironmentObject var model: AppModel
    let file: MediaFile

    var body: some View {
        let prog = model.wifi.progress[file.name]
        let isSaved = model.wifi.saved.contains(file.name)
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.card2)
                    .frame(width: 44, height: 44)
                Image(systemName: file.isPhoto ? "photo" : "video")
                    .foregroundColor(.accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(file.baseName)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text("\(file.dateText) · \(file.sizeText)")
                    .font(.system(size: 11))
                    .foregroundColor(.muted)
            }
            Spacer()
            if isSaved {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                    Text("В Фото")
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.good)
            } else if let p = prog {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.7).tint(.accent)
                    Text("\(Int(p * 100))%")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(.muted)
                }
            } else {
                Button {
                    model.wifi.saveToPhotos(file)
                } label: {
                    Text("Сохранить")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.card2)
                        .clipShape(Capsule())
                }
            }
        }
        .padding(10)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
