import Foundation
import CoreBluetooth

enum Proto {
    static let serviceUUID = CBUUID(string: "0000AA12-0000-1000-8000-00805F9B34FB")
    static let cmdUUID     = CBUUID(string: "0000AA13-0000-1000-8000-00805F9B34FB")
    static let notifyUUID  = CBUUID(string: "0000AA14-0000-1000-8000-00805F9B34FB")
    static let fileUUID    = CBUUID(string: "0000AA15-0000-1000-8000-00805F9B34FB")

    enum Cmd {
        static let capacity: UInt8 = 0x16
        static let battery: UInt8 = 0x17
        static let takePhoto: UInt8 = 0x22
        static let recordVideo: UInt8 = 0x23
        static let stopRecord: UInt8 = 0x24
        static let wifiInfo: UInt8 = 0x25
        static let pullPhoto: UInt8 = 0x36
        static let pullThumbStatus: UInt8 = 0x37
        static let openWifi: UInt8 = 0x39
        static let pullThumbCount: UInt8 = 0x40
        static let thumbCount: UInt8 = 0x42
        static let fileDownloadFinish: UInt8 = 0x44
        static let actionSync: UInt8 = 0x45
        static let batteryPush: UInt8 = 0x53
        static let deviceInfo: UInt8 = 0x55
        static let setCaptureStyle: UInt8 = 0x35
        static let setCaptureDirection: UInt8 = 0x61
        static let live: UInt8 = 0x67
        static let supportFunction: UInt8 = 0x95
        static let photoStart: UInt8 = 0x97
        static let photoTrans: UInt8 = 0x98
        static let photoEnd: UInt8 = 0x99
    }

    struct Frame {
        let cmd: UInt8
        let payload: [UInt8]
    }

    /// Command frame: AB 55 len_hi len_lo | cmd payload... | crc(sum & 0xFF)
    static func frame(_ cmd: UInt8, _ payload: [UInt8] = []) -> Data {
        var body: [UInt8] = [cmd]
        body.append(contentsOf: payload)
        let len = body.count + 1
        var out: [UInt8] = [0xAB, 0x55, UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)]
        out.append(contentsOf: body)
        var crc: UInt8 = 0
        for b in body { crc = crc &+ b }
        out.append(crc)
        return Data(out)
    }

    /// Response frame on AA14: AC 55 len_hi len_lo | cmd payload... | crc
    static func parseCommandFrames(_ buf: inout [UInt8]) -> [Frame] {
        var out: [Frame] = []
        var i = 0
        let n = buf.count
        while i + 4 <= n {
            if buf[i] != 0xAC || buf[i + 1] != 0x55 { i += 1; continue }
            let len = Int(buf[i + 2]) << 8 | Int(buf[i + 3])
            if len < 2 || len > 4096 { i += 2; continue }
            if i + 4 + len > n { break }
            let cmd = buf[i + 4]
            var payload: [UInt8] = []
            if len > 2 { payload = Array(buf[(i + 5)..<(i + 4 + len - 1)]) }
            out.append(Frame(cmd: cmd, payload: payload))
            i += 4 + len
        }
        if i > 0 { buf.removeFirst(i) }
        return out
    }

    /// File frames on AA15: 52 58 len_hi len_lo | cmd payload crc | 58 52.
    /// `len` counts cmd + payload + crc. A single notification may carry only part
    /// of a frame (ATT MTU), so keep an accumulating buffer.
    static func parseFileFrames(_ buf: inout [UInt8]) -> [Frame] {
        var out: [Frame] = []
        var i = 0
        let n = buf.count
        while i + 4 <= n {
            if buf[i] != 0x52 || buf[i + 1] != 0x58 { i += 1; continue }
            let len = Int(buf[i + 2]) << 8 | Int(buf[i + 3])
            if len < 2 || len > 4096 { i += 2; continue }
            let total = 4 + len + 2
            if i + total > n { break }
            let cmd = buf[i + 4]
            var payload: [UInt8] = []
            if len > 2 { payload = Array(buf[(i + 5)..<(i + 4 + len - 1)]) }
            out.append(Frame(cmd: cmd, payload: payload))
            i += total
        }
        if i > 0 { buf.removeFirst(i) }
        return out
    }

    /// SSID is sent as NUL-terminated ASCII bytes, sometimes with a trailing flag byte.
    static func ssidString(_ payload: [UInt8]) -> String? {
        var bytes = payload
        while let last = bytes.last, last == 0 || last == 0x0A || last == 0x0D || last == 0x20 || last == 0x09 {
            bytes.removeLast()
        }
        guard bytes.count >= 4 else { return nil }
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return nil }
        let s = String(bytes: bytes, encoding: .ascii) ?? ""
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
