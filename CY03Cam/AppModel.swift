import Foundation
import Combine
import SwiftUI

enum PreviewPhase: Equatable {
    case idle
    case askingSSID
    case waitWifi(ssid: String)
    case failed(String)
}

final class AppModel: ObservableObject {
    let ble = GlassesBLE()
    let wifi = WifiService()
    let rtsp = RTSPStream()

    @Published var previewPhase: PreviewPhase = .idle
    @Published var galleryActive = false

    private var cancellables = Set<AnyCancellable>()

    init() {
        ble.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        wifi.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        rtsp.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        ble.onSSID = { [weak self] ssid in self?.handleSSID(ssid) }
    }

    // MARK: - Preview

    func startPreview() {
        guard ble.connected else {
            previewPhase = .failed("Сначала подключите очки на вкладке «Камера»")
            return
        }
        rtsp.stop()
        ble.wifiSSID = nil
        previewPhase = .askingSSID
        ble.send(Proto.Cmd.live, [0x30])
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { [weak self] in
            guard let self = self else { return }
            if case .askingSSID = self.previewPhase {
                self.previewPhase = .failed("Очки не прислали имя Wi-Fi сети. Попробуйте ещё раз.")
            }
        }
    }

    func retryPreview() {
        guard ble.connected else { return }
        guard case .waitWifi = previewPhase else {
            startPreview()
            return
        }
        rtsp.stop()
        rtsp.start()
    }

    private func handleSSID(_ ssid: String) {
        switch previewPhase {
        case .askingSSID:
            previewPhase = .waitWifi(ssid: ssid)
            rtsp.start()
        case .waitWifi:
            previewPhase = .waitWifi(ssid: ssid)
        default:
            break
        }
    }

    func stopPreview() {
        rtsp.stop()
        if previewPhase != .idle {
            ble.send(Proto.Cmd.fileDownloadFinish, [0x30, 0x01])
        }
        previewPhase = .idle
        ble.wifiSSID = nil
    }

    // MARK: - Gallery (files over glasses Wi-Fi)

    func startGalleryWifi() {
        guard ble.connected else { return }
        ble.wifiSSID = nil
        galleryActive = true
        ble.send(Proto.Cmd.openWifi, [0x30])
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self = self else { return }
            if self.ble.wifiSSID == nil && self.galleryActive {
                self.wifi.status = "Очки не прислали имя сети. Проверьте связь по Bluetooth."
            }
        }
    }

    func stopGalleryWifi() {
        ble.send(Proto.Cmd.fileDownloadFinish, [0x30, 0x01])
        galleryActive = false
        ble.wifiSSID = nil
        wifi.reset()
    }
}
