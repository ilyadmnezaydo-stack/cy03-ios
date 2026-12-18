import Foundation
import UIKit
import Photos

struct MediaFile: Identifiable, Hashable {
    let folder: String
    let name: String
    let sizeKiB: Int
    let created: String
    let type: Int

    var id: String { name }
    var ext: String { (name as NSString).pathExtension.lowercased() }
    var baseName: String { (name as NSString).lastPathComponent }
    var isPhoto: Bool { ext == "jpg" || ext == "jpeg" || ext == "png" }
    var isVideo: Bool { ext == "mp4" || ext == "mov" }

    var sizeText: String {
        if sizeKiB >= 1024 {
            return String(format: "%.1f МБ", Double(sizeKiB) / 1024.0)
        }
        return "\(sizeKiB) КБ"
    }

    var dateText: String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMddHHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        let compact = created.replacingOccurrences(of: " ", with: "")
        if let d = f.date(from: compact) {
            let o = DateFormatter()
            o.dateFormat = "dd.MM.yyyy HH:mm"
            return o.string(from: d)
        }
        return created
    }
}

final class WifiService: ObservableObject {
    @Published var files: [MediaFile] = []
    @Published var reachable = false
    @Published var busy = false
    @Published var status = ""
    @Published var progress: [String: Double] = [:]
    @Published var saved: Set<String> = []
    @Published var rawInfo: String = ""

    private let hosts = ["192.168.169.1", "192.168.49.207"]
    private var activeHost: String?
    private let queue = DispatchQueue(label: "cy03.wifi", qos: .userInitiated)

    func reset() {
        files = []
        reachable = false
        status = ""
        progress = [:]
        saved = []
        rawInfo = ""
        activeHost = nil
    }

    // MARK: - List

    func refreshList() {
        guard !busy else { return }
        busy = true
        status = "Ищу сеть очков…"
        queue.async { [weak self] in
            guard let self = self else { return }
            for host in self.hosts {
                guard let body = self.httpGet(host: host, path: "/app/getfilelist", timeout: 8) else { continue }
                let parsed = WifiService.parseList(body)
                DispatchQueue.main.async {
                    self.activeHost = host
                    self.reachable = true
                    self.files = parsed
                    self.busy = false
                    self.rawInfo = parsed.isEmpty ? String(decoding: body.prefix(700), as: UTF8.self) : ""
                    self.status = parsed.isEmpty ? "На очках нет фото и видео" : "Файлов: \(parsed.count)"
                }
                return
            }
            DispatchQueue.main.async {
                self.reachable = false
                self.busy = false
                self.status = "Сеть очков не отвечает. Подключите iPhone к Wi-Fi очков."
            }
        }
    }

    // MARK: - Download and save

    func saveToPhotos(_ file: MediaFile) {
        if progress[file.name] != nil || saved.contains(file.name) { return }
        guard let host = activeHost else {
            status = "Сначала обновите список"
            return
        }
        let expected = file.sizeKiB * 1024
        progress[file.name] = 0
        queue.async { [weak self] in
            guard let self = self else { return }
            let data = self.httpGet(host: host, path: "/" + file.name, timeout: 90, expected: expected) { p in
                DispatchQueue.main.async { self.progress[file.name] = p }
            }
            guard let body = data, !body.isEmpty else {
                DispatchQueue.main.async {
                    self.progress[file.name] = nil
                    self.status = "Не удалось скачать \(file.baseName)"
                }
                return
            }
            self.store(data: body, file: file)
        }
    }

    func saveAllPhotos() {
        let photos = files.filter { $0.isPhoto && !saved.contains($0.name) && progress[$0.name] == nil }
        for p in photos { saveToPhotos(p) }
    }

    private func store(data: Data, file: MediaFile) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] st in
            guard st == .authorized || st == .limited else {
                DispatchQueue.main.async {
                    self?.progress[file.name] = nil
                    self?.status = "Нет доступа к Фото: Настройки → Фото → Очки CY03"
                }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                if file.isPhoto {
                    if let img = UIImage(data: data) {
                        PHAssetChangeRequest.creationRequestForAsset(from: img)
                    }
                } else if file.isVideo {
                    let url = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString + "." + file.ext)
                    try? data.write(to: url)
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }
            } completionHandler: { [weak self] ok, err in
                DispatchQueue.main.async {
                    self?.progress[file.name] = nil
                    if ok {
                        self?.saved.insert(file.name)
                        self?.status = "Сохранено в Фото: \(file.baseName)"
                    } else {
                        let why = err.map { " (\($0.localizedDescription))" } ?? ""
                        self?.status = "Не сохранилось: \(file.baseName)\(why)"
                    }
                }
            }
        }
    }

    // MARK: - HTTP over raw socket

    private func httpGet(host: String, path: String, timeout: TimeInterval, expected: Int = 0,
                         onProgress: ((Double) -> Void)? = nil) -> Data? {
        guard let fd = openTCPSocket(host: host, port: 80, timeout: 4) else { return nil }
        defer { close(fd) }
        setSocketTimeout(fd, seconds: timeout)

        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
        let req = "GET \(encoded) HTTP/1.0\r\nHost: \(host)\r\nConnection: close\r\n\r\n"
        let reqBytes = Array(req.utf8)
        let sentOK = reqBytes.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var off = 0
            while off < raw.count {
                let n = send(fd, base.advanced(by: off), raw.count - off, 0)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
        if !sentOK { return nil }

        var raw = Data()
        var tmp = [UInt8](repeating: 0, count: 32768)
        var lastTick = Date.distantPast
        while true {
            let n = recv(fd, &tmp, tmp.count, 0)
            if n > 0 {
                raw.append(contentsOf: tmp[0..<n])
            } else {
                break
            }
            if expected > 0, let cb = onProgress {
                let now = Date()
                if now.timeIntervalSince(lastTick) > 0.15 {
                    lastTick = now
                    cb(min(1.0, Double(raw.count) / Double(expected)))
                }
            }
            if raw.count > 400_000_000 { break }
        }
        guard let headerEnd = raw.range(of: Data([13, 10, 13, 10])) else { return nil }
        let headerData = raw.subdata(in: raw.startIndex..<headerEnd.lowerBound)
        let header = String(data: headerData, encoding: .isoLatin1) ?? ""
        let firstLine = header.components(separatedBy: "\r\n").first ?? ""
        if !firstLine.contains(" 200") { return nil }
        var body = raw.subdata(in: headerEnd.upperBound..<raw.endIndex)
        if header.lowercased().contains("transfer-encoding: chunked") {
            guard let decoded = WifiService.dechunk(body) else { return nil }
            body = decoded
        }
        onProgress?(1.0)
        return body
    }

    private static func dechunk(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        var out = Data()
        var i = 0
        let n = bytes.count
        while i < n {
            var j = i
            while j + 1 < n && !(bytes[j] == 13 && bytes[j + 1] == 10) { j += 1 }
            if j + 1 >= n { break }
            guard let line = String(bytes: bytes[i..<j], encoding: .ascii) else { return nil }
            let hexPart = line.split(separator: ";").first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard let size = Int(hexPart, radix: 16) else { return nil }
            i = j + 2
            if size == 0 { break }
            if i + size > n {
                out.append(contentsOf: bytes[i..<n])
                break
            }
            out.append(contentsOf: bytes[i..<(i + size)])
            i += size + 2
        }
        return out
    }

    private static func parseList(_ data: Data) -> [MediaFile] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = obj["info"] as? [[String: Any]] else { return [] }
        var out: [MediaFile] = []
        for folder in info {
            let folderName = folder["folder"] as? String ?? ""
            let fs = folder["files"] as? [[String: Any]] ?? []
            for f in fs {
                let name = f["name"] as? String ?? ""
                if name.isEmpty { continue }
                let size: Int
                if let v = f["size"] as? Int { size = v }
                else if let v = f["size"] as? Double { size = Int(v) }
                else if let v = f["size"] as? String { size = Int(v) ?? 0 }
                else { size = 0 }
                let created = (f["createtimestamp"] as? String) ?? (f["createtimestr"] as? String) ?? ""
                let type = f["type"] as? Int ?? 0
                let mf = MediaFile(folder: folderName, name: name, sizeKiB: size, created: created, type: type)
                if mf.isPhoto || mf.isVideo { out.append(mf) }
            }
        }
        return out.sorted { $0.created > $1.created }
    }
}
