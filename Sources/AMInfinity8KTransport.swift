import Foundation
import IOKit
import IOKit.hid

enum AM8KProtocol {
    static let vendorID = 0x3151
    static let donglePID = 0x5007
    static let wiredPID = 0x402A
    static let usagePage = 0xFFFF
    static let usage = 0x02
    static let reportSize = 64

    static let keySlots: [(controlID: Int, am30KeyID: UInt8, offset: Int)] = [
        (1, 0, 0),   // Left
        (2, 1, 4),   // Right
        (3, 2, 8),   // Middle
        (4, 3, 12),  // Forward
        (5, 4, 16),  // Back
        (6, 14, 56), // Scroll Up
        (7, 15, 60)  // Scroll Down
    ]

    static func checksum(_ slice: ArraySlice<UInt8>) -> UInt8 {
        let sum = slice.reduce(0) { ($0 + Int($1)) & 0xFF }
        return UInt8((0xFF - sum) & 0xFF)
    }

    /// Format A: Standard command (checksum at byte 7 over bytes 0...6).
    static func formatA(_ cmd: UInt8, args: [UInt8] = []) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: reportSize)
        b[0] = cmd
        for (i, v) in args.prefix(6).enumerated() { b[1 + i] = v }
        b[7] = checksum(b[0...6])
        return b
    }

    /// Format B: Read-Modify-Write 64-byte block (checksum at byte 7 over bytes 0...6).
    static func formatB(template: [UInt8], writeCmd: UInt8, mutate: (inout [UInt8]) -> Void) throws -> [UInt8] {
        guard template.count == reportSize else { throw MouseError.message("8K 模板长度无效，停止写入") }
        var b = template
        b[0] = writeCmd
        mutate(&b)
        b[7] = checksum(b[0...6])
        return b
    }

    /// Format C: Extended payload (7-byte header, checksum at byte 7 over bytes 0...6, data at 8..<64).
    static func formatC(header: [UInt8], data: [UInt8]) throws -> [UInt8] {
        guard header.count == 7, data.count <= reportSize - 8 else { throw MouseError.message("8K 扩展帧长度无效") }
        var b = [UInt8](repeating: 0, count: reportSize)
        for i in 0..<7 { b[i] = header[i] }
        b[7] = checksum(b[0...6])
        for (i, v) in data.enumerated() { b[8 + i] = v }
        return b
    }

    /// Format D: Dock RGB light command 0x08 (8-byte header 0...7, checksum at BYTE 8 over 0...7).
    static func formatD(effect: UInt8, speed: UInt8, brightness: UInt8, option: UInt8, r: UInt8, g: UInt8, b: UInt8) -> [UInt8] {
        var pkt = [UInt8](repeating: 0, count: reportSize)
        pkt[0] = 0x08
        pkt[1] = effect
        pkt[2] = speed
        pkt[3] = brightness
        pkt[4] = option
        pkt[5] = r
        pkt[6] = g
        pkt[7] = b
        pkt[8] = checksum(pkt[0...7])
        return pkt
    }

    /// Format E: Raw dongle control (no checksum).
    static func formatRaw(_ cmd: UInt8, arg: UInt8? = nil) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: reportSize)
        b[0] = cmd
        if let arg { b[1] = arg }
        return b
    }

    static func routeReady(_ resp: [UInt8]) -> Bool {
        guard resp.count >= 7 else { return false }
        return resp[5] == 0x01 || (resp[0] == 0x00 && resp[4] == 0x00 && resp[6] == 0x02)
    }

    // MARK: - Battery Parsing

    static func parseBattery(dockStatus: [UInt8]?, liveD6: [UInt8]?) throws -> BatteryState {
        var spare: Int? = nil
        if let dock = dockStatus, dock.count > 10 {
            let v = Int(dock[10])
            if (1...100).contains(v) { spare = v }
        }
        if let d6 = liveD6, d6.count >= 4, d6[0] == 0xD6, d6[2] != 0 {
            let pct = Int(d6[3])
            guard (0...100).contains(pct) else { throw MouseError.message("8K 电量数值无效") }
            return BatteryState(percent: pct, charging: d6[1] == 1, rawPayload: d6, sparePercent: spare)
        }
        if let dock = dockStatus, dock.count > 2 {
            let pct = Int(dock[2])
            guard (0...100).contains(pct) else { throw MouseError.message("8K 底座电量数值无效") }
            return BatteryState(percent: pct, charging: nil, rawPayload: dock, sparePercent: spare)
        }
        throw MouseError.message("8K 电量响应无效")
    }

    // MARK: - DPI Parsing & RMW Encoding

    static func parseDPI(_ bytes: [UInt8]) throws -> DPIState {
        guard bytes.count == reportSize, bytes[0] == 0xD4 else { throw MouseError.message("8K DPI 响应无效") }
        let current = Int(bytes[2])
        let count = Int(bytes[3])
        guard (1...8).contains(count), current < count else { throw MouseError.message("8K DPI 档位数量或索引无效") }
        let stages = (0..<8).map { i in
            DPIStage(index: i, x: word(bytes, 8 + i * 2), y: word(bytes, 24 + i * 2))
        }
        guard stages.prefix(count).allSatisfy({ (50...30000).contains($0.x) && (50...30000).contains($0.y) }) else {
            throw MouseError.message("8K DPI 数值超出已知范围，停止写入")
        }
        return DPIState(currentIndex: current, stageCount: count, stages: stages, rawPayload: bytes)
    }

    static func expectedDPIPayload(_ state: DPIState, replacing stage: DPIStage) -> [UInt8] {
        var bytes = state.rawPayload
        guard bytes.count == reportSize, (0..<8).contains(stage.index) else { return bytes }
        let xOff = 8 + stage.index * 2
        let yOff = 24 + stage.index * 2
        bytes.replaceSubrange(xOff..<(xOff + 2), with: littleEndian(stage.x))
        bytes.replaceSubrange(yOff..<(yOff + 2), with: littleEndian(stage.y))
        return bytes
    }

    static func encodeDPIWrite(_ state: DPIState, replacing stage: DPIStage) throws -> [UInt8] {
        guard state.rawPayload.count == reportSize, state.rawPayload[0] == 0xD4 else {
            throw MouseError.message("缺少有效的 8K DPI 模板，停止写入")
        }
        guard (0..<8).contains(stage.index) else { throw MouseError.message("8K DPI 档位索引无效") }
        return try formatB(template: state.rawPayload, writeCmd: 0x54) { b in
            let xOff = 8 + stage.index * 2
            let yOff = 24 + stage.index * 2
            b.replaceSubrange(xOff..<(xOff + 2), with: littleEndian(stage.x))
            b.replaceSubrange(yOff..<(yOff + 2), with: littleEndian(stage.y))
        }
    }

    // Key Mapping and Dock Lighting protocol helpers are defined as extensions
    // in KeyMapping.swift and Lighting.swift to match AM-Native's modular build targets.
}

final class AMInfinity8KTransport {
    private let device: IOHIDDevice
    let isDongle: Bool
    var trace: ((String) -> Void)?

    init(device: IOHIDDevice, isDongle: Bool) {
        self.device = device
        self.isDongle = isDongle
    }

    private func setFeature(_ pkt: [UInt8]) throws {
        trace?("8K TX " + pkt.map { String(format: "%02x", $0) }.joined(separator: " "))
        let code = IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 0x00, pkt, pkt.count)
        guard code == kIOReturnSuccess else {
            throw MouseError.message(String(format: "8K HID 写入失败 0x%08x", code))
        }
    }

    private func getFeature() throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: AM8KProtocol.reportSize)
        var len = buf.count
        let code = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 0x00, &buf, &len)
        guard code == kIOReturnSuccess else {
            throw MouseError.message(String(format: "8K HID 读取失败 0x%08x", code))
        }
        let bytes = Array(buf.prefix(len))
        trace?("8K RX " + bytes.map { String(format: "%02x", $0) }.joined(separator: " "))
        return bytes
    }

    func queryDirect(_ pkt: [UInt8], expectResponse: Bool = true, delayMs: UInt32 = 30) throws -> [UInt8] {
        try setFeature(pkt)
        if !expectResponse {
            Thread.sleep(forTimeInterval: 0.005)
            return []
        }
        Thread.sleep(forTimeInterval: Double(delayMs) / 1000.0)
        var rx = try getFeature()
        for attempt in 1...3 {
            if rx.contains(where: { $0 != 0 }) { break }
            Thread.sleep(forTimeInterval: Double(30 * attempt) / 1000.0)
            rx = try getFeature()
        }
        Thread.sleep(forTimeInterval: 0.005)
        return rx
    }

    func pollDockStatus() throws -> [UInt8] {
        try queryDirect(AM8KProtocol.formatRaw(0xF7), expectResponse: true, delayMs: 30)
    }

    func queryMouse(_ mousePkt: [UInt8], expectResponse: Bool = true) throws -> [UInt8] {
        if !isDongle {
            return try queryDirect(mousePkt, expectResponse: expectResponse, delayMs: 30)
        }
        var lastError: Error?
        for attempt in 1...3 {
            do {
                // Step 1: Request forwarding channel
                try setFeature(AM8KProtocol.formatRaw(0xF6, arg: 0x05))
                // Step 2: Poll 0xF7 until mouse route is ready (timeout 3s)
                let readyDeadline = Date().addingTimeInterval(3.0)
                var ready = false
                while Date() < readyDeadline {
                    let st = try pollDockStatus()
                    if st.count > 4, st[4] == 0x01 {
                        throw MouseError.message("8K 鼠标当前休眠或离线，请移动鼠标唤醒后重试。")
                    }
                    if AM8KProtocol.routeReady(st) { ready = true; break }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                guard ready else { throw MouseError.message("8K 接收器转发通道等待超时，请重试。") }
                // Step 3: Set forwarded packet length = 64 (0x40)
                try setFeature(AM8KProtocol.formatRaw(0xFE, arg: 0x40))
                // Step 4: Send 64B mouse packet
                try setFeature(mousePkt)
                // Step 5: Poll 0xF7 until completion or response ready
                if !expectResponse {
                    let writeDeadline = Date().addingTimeInterval(3.0)
                    var done = false
                    while Date() < writeDeadline {
                        let st = try pollDockStatus()
                        if AM8KProtocol.routeReady(st) { done = true; break }
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                    guard done else { throw MouseError.message("8K 写入确认超时，请重试。") }
                    return []
                } else {
                    let respDeadline = Date().addingTimeInterval(5.0)
                    var gotResp = false
                    while Date() < respDeadline {
                        let st = try pollDockStatus()
                        if !st.isEmpty, (st[0] == 0x01 || st[0] == mousePkt[0]) { gotResp = true; break }
                        Thread.sleep(forTimeInterval: 0.1)
                    }
                    guard gotResp else { throw MouseError.message("8K 鼠标响应超时，请唤醒鼠标后重试。") }
                    // Step 6: Wait 10ms, then fetch response via 0xFC
                    Thread.sleep(forTimeInterval: 0.01)
                    return try queryDirect(AM8KProtocol.formatRaw(0xFC), expectResponse: true, delayMs: 30)
                }
            } catch {
                lastError = error
                Thread.sleep(forTimeInterval: 0.1)
                if attempt == 3 {
                    _ = try? setFeature(AM8KProtocol.formatRaw(0xF6, arg: 0x00))
                }
            }
        }
        throw lastError ?? MouseError.message("8K 通信失败")
    }

    func readProfile() throws -> Int {
        let resp = try queryMouse(AM8KProtocol.formatA(0x85), expectResponse: true)
        guard resp.count >= 2, resp[0] == 0x85, resp[1] < 8 else {
            throw MouseError.message("8K 配置编号无效")
        }
        return Int(resp[1])
    }

    func readDPI(profile: Int) throws -> DPIState {
        let resp = try queryMouse(AM8KProtocol.formatA(0xD4, args: [UInt8(profile)]), expectResponse: true)
        return try AM8KProtocol.parseDPI(resp)
    }

    func readBattery() throws -> BatteryState {
        var dockStatus: [UInt8]? = nil
        if isDongle {
            dockStatus = try pollDockStatus()
            if let st = dockStatus, st.count > 4, st[4] == 0x01 {
                return try AM8KProtocol.parseBattery(dockStatus: dockStatus, liveD6: nil)
            }
        }
        let d6 = try? queryMouse(AM8KProtocol.formatA(0xD6), expectResponse: true)
        return try AM8KProtocol.parseBattery(dockStatus: dockStatus, liveD6: d6)
    }

    func writeDPIStage(_ stage: DPIStage, expectedProfile: Int) throws {
        guard (0..<8).contains(stage.index), [stage.x, stage.y].allSatisfy({ (50...30000).contains($0) && $0 % 50 == 0 }) else {
            throw MouseError.message("DPI 需为 50–30000 之间的 50 倍数")
        }
        guard try readProfile() == expectedProfile else { throw MouseError.message("设备配置已切换，写入取消") }
        let current = try readDPI(profile: expectedProfile)
        let pkt = try AM8KProtocol.encodeDPIWrite(current, replacing: stage)
        _ = try queryMouse(pkt, expectResponse: false)
        Thread.sleep(forTimeInterval: 0.15)
    }

    func firmwareVersions() -> [String: String] {
        var versions: [String: String] = [:]
        if let soc = try? queryMouse(AM8KProtocol.formatA(0x80), expectResponse: true), soc.count >= 3, soc[0] == 0x80 {
            versions["mouse"] = String(format: "0x%04X", word(soc, 1))
        }
        if isDongle {
            if let usb = try? queryDirect(AM8KProtocol.formatA(0xF0), expectResponse: true), usb.count >= 3, usb[0] == 0xF0 {
                versions["dongle"] = String(format: "0x%04X", word(usb, 1))
                Thread.sleep(forTimeInterval: 0.5)
            }
            if let rf = try? queryDirect(AM8KProtocol.formatA(0xFB), expectResponse: true), rf.count >= 4 {
                versions["dongleRF"] = "RF \(rf[3])"
            }
            if let led = try? queryDirect(AM8KProtocol.formatA(0xAE), expectResponse: true), led.count >= 3, led[0] == 0xAE {
                versions["dongleLED"] = String(format: "0x%04X", word(led, 1))
            }
        }
        return versions
    }
}
