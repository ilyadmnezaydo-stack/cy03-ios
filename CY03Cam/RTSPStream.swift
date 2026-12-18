import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import UIKit

enum RTSPState: Equatable {
    case idle
    case connecting
    case playing
    case failed(String)
}

/// Minimal RTSP/RTP H.264 client over TCP interleaved transport.
/// Produces frames directly into AVSampleBufferDisplayLayer.
final class RTSPStream: ObservableObject {
    let displayLayer = AVSampleBufferDisplayLayer()

    @Published private(set) var state: RTSPState = .idle
    @Published private(set) var streamInfo: String = ""
    @Published private(set) var fps: Int = 0

    private let queue = DispatchQueue(label: "cy03.rtsp", qos: .userInitiated)
    private let lock = NSLock()
    private var _running = false
    private var running: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _running
        }
        set {
            lock.lock()
            _running = newValue
            lock.unlock()
        }
    }

    private var sock: Int32 = -1
    private var rx: [UInt8] = []

    private var cseq = 0
    private var sessionId = ""
    private var videoChannel: UInt8 = 0
    private var hasAudio = false
    private var videoControl: String?
    private var audioControl: String?

    private var sps: [UInt8]?
    private var pps: [UInt8]?
    private var formatDesc: CMFormatDescription?
    private var auData = Data()
    private var auHasIDR = false
    private var auTS: UInt32 = 0
    private var fuBuf: [UInt8]?

    private var frameCount = 0
    private var fpsStart = Date()

    init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.black.cgColor
    }

    // MARK: - Public control (call on main)

    func start(host: String = "192.168.169.1", port: UInt16 = 554) {
        stopInternal()
        resetDecoder()
        state = .connecting
        running = true
        queue.async { [weak self] in
            self?.run(host: host, port: port)
        }
    }

    func stop() {
        stopInternal()
        running = false
        if state != .idle { state = .idle }
    }

    private func stopInternal() {
        let fd = sock
        sock = -1
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        running = false
    }

    private func resetDecoder() {
        cseq = 0
        sessionId = ""
        videoChannel = 0
        hasAudio = false
        videoControl = nil
        audioControl = nil
        sps = nil
        pps = nil
        formatDesc = nil
        auData = Data()
        auHasIDR = false
        fuBuf = nil
        rx.removeAll()
        frameCount = 0
        fpsStart = Date()
        streamInfo = ""
        fps = 0
        displayLayer.flush()
    }

    private func setState(_ s: RTSPState) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.state != s { self.state = s }
        }
    }

    // MARK: - Session loop

    private func run(host: String, port: UInt16) {
        let url = "rtsp://\(host):\(port)/h264"
        var attempt = 0
        while running && attempt < 120 {
            attempt += 1
            if let fd = openTCPSocket(host: host, port: port, timeout: 3) {
                setSocketTimeout(fd, seconds: 5)
                sock = fd
                rx.removeAll()
                var ok = false
                if handshake(url: url) {
                    ok = true
                    readLoop()
                }
                closeSock()
                if ok && running {
                    // stream ended unexpectedly; give the glasses a moment then reconnect
                    Thread.sleep(forTimeInterval: 0.6)
                } else if running {
                    Thread.sleep(forTimeInterval: 0.8)
                }
            } else {
                Thread.sleep(forTimeInterval: 1.0)
            }
        }
        if running {
            running = false
            setState(.failed("Поток не отвечает. Проверьте, что iPhone в Wi-Fi сети очков."))
        }
    }

    private func closeSock() {
        let fd = sock
        sock = -1
        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
    }

    // MARK: - Socket read helpers

    private func sendRaw(_ text: String) -> Bool {
        guard sock >= 0 else { return false }
        let bytes = Array(text.utf8)
        return bytes.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var off = 0
            while off < raw.count {
                let n = send(sock, base.advanced(by: off), raw.count - off, 0)
                if n <= 0 { return false }
                off += n
            }
            return true
        }
    }

    private func fillBuf(timeoutMs: Int32 = 4000) -> Bool {
        guard sock >= 0 else { return false }
        var pfd = pollfd(fd: sock, events: Int16(POLLIN), revents: 0)
        let pr = poll(&pfd, 1, timeoutMs)
        if pr <= 0 { return false }
        var tmp = [UInt8](repeating: 0, count: 16384)
        let n = recv(sock, &tmp, tmp.count, 0)
        if n <= 0 { return false }
        rx.append(contentsOf: tmp[0..<n])
        return true
    }

    private func readExact(_ n: Int, timeoutMs: Int32 = 5000) -> [UInt8]? {
        while rx.count < n {
            if !running { return nil }
            if !fillBuf(timeoutMs: timeoutMs) { return nil }
        }
        let out = Array(rx[0..<n])
        rx.removeFirst(n)
        return out
    }

    private func readLine(timeoutMs: Int32 = 5000) -> String? {
        while true {
            if rx.count >= 2 {
                var i = 0
                while i + 1 < rx.count {
                    if rx[i] == 13 && rx[i + 1] == 10 {
                        let lineBytes = Array(rx[0..<i])
                        rx.removeFirst(i + 2)
                        return String(bytes: lineBytes, encoding: .isoLatin1)
                    }
                    i += 1
                }
            }
            if !running { return nil }
            if !fillBuf(timeoutMs: timeoutMs) { return nil }
        }
    }

    private struct Resp {
        let status: Int
        let headers: [String: String]
        let body: Data
    }

    private func readResponse() -> Resp? {
        guard let first = readLine() else { return nil }
        guard first.hasPrefix("RTSP/") || first.hasPrefix("HTTP/") else { return nil }
        var headers: [String: String] = [:]
        while let line = readLine() {
            if line.isEmpty { break }
            if let idx = line.firstIndex(of: ":") {
                let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        var body = Data()
        if let clStr = headers["content-length"], let cl = Int(clStr), cl > 0, cl < 1_000_000 {
            if let bytes = readExact(cl) { body = Data(bytes) }
        }
        let parts = first.split(separator: " ")
        let status = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
        return Resp(status: status, headers: headers, body: body)
    }

    private func request(_ text: String) -> Resp? {
        if !sendRaw(text) { return nil }
        return readResponse()
    }

    private func nextCSeq() -> Int {
        cseq += 1
        return cseq
    }

    // MARK: - RTSP handshake

    private func handshake(url: String) -> Bool {
        guard let describe = request("DESCRIBE \(url) RTSP/1.0\r\nAccept: application/sdp\r\nCSeq: \(nextCSeq())\r\n\r\n"),
              describe.status == 200,
              let sdp = String(data: describe.body, encoding: .isoLatin1) else { return false }
        parseSDP(sdp)

        let trackURL: String
        if let c = videoControl, !c.isEmpty {
            trackURL = c.hasPrefix("rtsp://") ? c : url + "/" + c
        } else {
            trackURL = url
        }
        guard let setup = request("SETUP \(trackURL) RTSP/1.0\r\nCSeq: \(nextCSeq())\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n\r\n"),
              setup.status == 200 else { return false }
        if let s = setup.headers["session"] {
            sessionId = s.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? s
        }
        if let t = setup.headers["transport"], let ch = RTSPStream.interleavedStart(t) {
            videoChannel = UInt8(ch)
        }

        if let ac = audioControl, !ac.isEmpty {
            let aURL = ac.hasPrefix("rtsp://") ? ac : url + "/" + ac
            if let s2 = request("SETUP \(aURL) RTSP/1.0\r\nCSeq: \(nextCSeq())\r\nTransport: RTP/AVP/TCP;unicast;interleaved=2-3\r\n\r\n"),
               s2.status == 200 {
                hasAudio = true
                if sessionId.isEmpty, let s = s2.headers["session"] {
                    sessionId = s.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? s
                }
            }
        }

        let play = request("PLAY \(url) RTSP/1.0\r\nCSeq: \(nextCSeq())\r\nSession: \(sessionId)\r\nRange: npt=0.000-\r\n\r\n")
        guard play?.status == 200 else { return false }
        setState(.playing)
        return true
    }

    private func parseSDP(_ sdp: String) {
        videoControl = nil
        audioControl = nil
        var kind: String?
        for raw in sdp.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("m=") {
                kind = line.dropFirst(2).split(separator: " ").first.map(String.init)
            } else if line.hasPrefix("a=control:") {
                let c = String(line.dropFirst("a=control:".count)).trimmingCharacters(in: .whitespaces)
                if kind == "video" { videoControl = c }
                else if kind == "audio" { audioControl = c }
            }
        }
    }

    private static func interleavedStart(_ transport: String) -> Int? {
        guard let r = transport.range(of: "interleaved=") else { return nil }
        let num = transport[r.upperBound...].prefix { $0.isNumber }
        return Int(num)
    }

    // MARK: - Streaming loop

    private func readLoop() {
        while running {
            guard let hdr = readExact(4, timeoutMs: 6000) else { break }
            if hdr[0] == 0x24 {
                // interleaved packet: $ <channel> <len16>
                let ch = hdr[1]
                let len = Int(hdr[2]) << 8 | Int(hdr[3])
                guard len > 0, len < 70000, let pkt = readExact(len, timeoutMs: 6000) else { break }
                if ch == videoChannel { handleRTP(pkt) }
            } else {
                // RTSP text message from server
                var line = String(bytes: hdr, encoding: .isoLatin1) ?? ""
                guard let rest = readLine() else { break }
                line += rest
                var headers: [String: String] = [:]
                while let l = readLine() {
                    if l.isEmpty { break }
                    if let idx = l.firstIndex(of: ":") {
                        headers[l[..<idx].lowercased()] = l[l.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                    }
                }
                if let cl = headers["content-length"], let n = Int(cl), n > 0, n < 1_000_000 {
                    _ = readExact(n)
                }
                if line.hasPrefix("OPTIONS") || line.hasPrefix("GET_PARAMETER") {
                    let cseqStr = headers["cseq"] ?? "0"
                    _ = sendRaw("RTSP/1.0 200 OK\r\nCSeq: \(cseqStr)\r\n\r\n")
                }
            }
        }
    }

    private func handleRTP(_ pkt: [UInt8]) {
        guard pkt.count >= 12 else { return }
        let marker = (pkt[1] & 0x80) != 0
        let ts = (UInt32(pkt[4]) << 24) | (UInt32(pkt[5]) << 16) | (UInt32(pkt[6]) << 8) | UInt32(pkt[7])
        var off = 12 + Int(pkt[0] & 0x0F) * 4
        if pkt[0] & 0x10 != 0 {
            guard pkt.count >= off + 4 else { return }
            let extWords = Int(pkt[off + 2]) << 8 | Int(pkt[off + 3])
            off += 4 + extWords * 4
        }
        guard off < pkt.count else { return }
        let payload = Array(pkt[off...])
        guard let first = payload.first else { return }
        let nalType = first & 0x1F

        switch nalType {
        case 1...23:
            emitNAL(payload, ts: ts)
        case 24: // STAP-A
            var i = 1
            let n = payload.count
            while i + 2 <= n {
                let sz = Int(payload[i]) << 8 | Int(payload[i + 1])
                i += 2
                if sz <= 0 || i + sz > n { break }
                emitNAL(Array(payload[i..<(i + sz)]), ts: ts)
                i += sz
            }
        case 28: // FU-A
            guard payload.count >= 2 else { return }
            let fuHdr = payload[1]
            let isStart = (fuHdr & 0x80) != 0
            let isEnd = (fuHdr & 0x40) != 0
            if isStart {
                let header = (first & 0xE0) | (fuHdr & 0x1F)
                fuBuf = [header]
                fuBuf?.append(contentsOf: payload[2...])
            } else if fuBuf != nil {
                fuBuf?.append(contentsOf: payload[2...])
            }
            if isEnd, let nal = fuBuf {
                fuBuf = nil
                emitNAL(nal, ts: ts)
            }
        default:
            break
        }
        if marker {
            flushAU()
        }
    }

    private func emitNAL(_ nal: [UInt8], ts: UInt32) {
        guard let first = nal.first else { return }
        let t = first & 0x1F
        if t == 7 { sps = nal; rebuildFormat(); return }
        if t == 8 { pps = nal; rebuildFormat(); return }
        if t == 9 { return }
        if auTS != ts && !auData.isEmpty { flushAU() }
        auTS = ts
        let len = UInt32(nal.count)
        auData.append(UInt8((len >> 24) & 0xFF))
        auData.append(UInt8((len >> 16) & 0xFF))
        auData.append(UInt8((len >> 8) & 0xFF))
        auData.append(UInt8(len & 0xFF))
        auData.append(contentsOf: nal)
        if t == 5 { auHasIDR = true }
    }

    private func rebuildFormat() {
        guard formatDesc == nil, let s = sps, let p = pps else { return }
        var fmt: CMFormatDescription?
        let status: OSStatus = s.withUnsafeBufferPointer { sp -> OSStatus in
            p.withUnsafeBufferPointer { pp -> OSStatus in
                guard let spb = sp.baseAddress, let ppb = pp.baseAddress else { return -1 }
                var pair: [UnsafePointer<UInt8>] = [spb, ppb]
                var sizes: [Int] = [s.count, p.count]
                return pair.withUnsafeBufferPointer { pb in
                    sizes.withUnsafeBufferPointer { sz in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 2,
                            parameterSetPointers: pb.baseAddress!,
                            parameterSetSizes: sz.baseAddress!,
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &fmt)
                    }
                }
            }
        }
        if status == noErr, let f = fmt {
            formatDesc = f
            let d = CMVideoFormatDescriptionGetDimensions(f)
            DispatchQueue.main.async { [weak self] in
                self?.streamInfo = "\(d.width)×\(d.height) H.264"
            }
        }
    }

    private func flushAU() {
        defer {
            auData = Data()
            auHasIDR = false
        }
        let ts = auTS
        guard !auData.isEmpty, let fd = formatDesc else { return }
        let len = auData.count
        var bb: CMBlockBuffer?
        let st1 = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: len,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: len,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &bb)
        guard st1 == kCMBlockBufferNoErr, let block = bb else { return }
        let st2: OSStatus = auData.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: len)
        }
        guard st2 == kCMBlockBufferNoErr else { return }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 90000),
            presentationTimeStamp: CMTime(value: Int64(ts), timescale: 90000),
            decodeTimeStamp: .invalid)
        var sizeArr = [len]
        var sb: CMSampleBuffer?
        let st3 = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: fd,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sizeArr,
            sampleBufferOut: &sb)
        guard st3 == noErr, let sample = sb else { return }
        CMSetAttachment(sample, key: kCMSampleAttachmentKey_NotSync,
                        value: auHasIDR ? kCFBooleanFalse : kCFBooleanTrue,
                        attachmentMode: kCMAttachmentMode_ShouldPropagate)
        CMSetAttachment(sample, key: kCMSampleAttachmentKey_DisplayImmediately,
                        value: kCFBooleanTrue,
                        attachmentMode: kCMAttachmentMode_ShouldPropagate)

        frameCount += 1
        let now = Date()
        if now.timeIntervalSince(fpsStart) >= 1.0 {
            let f = frameCount
            frameCount = 0
            fpsStart = now
            DispatchQueue.main.async { [weak self] in self?.fps = f }
        }
        DispatchQueue.main.async { [weak self] in
            guard let layer = self?.displayLayer else { return }
            if layer.status == .failed { layer.flush() }
            if layer.isReadyForMoreMediaData {
                layer.enqueue(sample)
            }
        }
    }
}
