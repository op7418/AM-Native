import Foundation

@main
struct CoreTests {
    static func check(_ test: @autoclosure () throws -> Bool) throws { let result = try test(); precondition(result) }
    static func main() throws {
        let payload: [UInt8] = [0,8,4,144,1,32,3,176,4,64,6,72,13,0,25,16,39,48,117,144,1,32,3,176,4,64,6,72,13,0,25,16,39,48,117]
        let dpi = try DPIState.parse(payload)
        try check(dpi.current.x == 3400 && dpi.current.y == 3400 && dpi.stageCount == 8)
        try check(dpi.stages.first?.x == 400 && dpi.stages.last?.y == 30000)
        let changed = expectedPayload(dpi, replacing: DPIStage(index: 0, x: 450, y: 450))
        let parsed = try DPIState.parse(changed)
        try check(parsed.stages[0].x == 450 && parsed.stages[0].y == 450)
        try check(Array(parsed.stages.dropFirst()) == Array(dpi.stages.dropFirst()))
        try check(parsed.currentIndex == dpi.currentIndex)
        try check(expectedPayload(parsed, replacing: dpi.stages[0]) == payload)
        for invalid in [Array(payload.prefix(10)), [UInt8](arrayLiteral: 0,9,0), [0,8,8] + Array(payload.dropFirst(3)), [1] + Array(payload.dropFirst())] {
            do { _ = try DPIState.parse(invalid); fatalError("Invalid DPI accepted") } catch {}
        }
        let battery = try BatteryState.parse([0,0,67,255,1,34,1])
        try check(battery.percent == 67 && battery.charging == false)
        try check(try BatteryState.parse([0,67,0]).charging == nil)
        do { _ = try BatteryState.parse([0,0,201,255,1,34,1]); fatalError("Invalid battery accepted") } catch {}
        func report(_ bytes: [UInt8], route: UInt8 = 128) -> [UInt8] { [0x14,UInt8(bytes.count),route] + bytes }
        let frame: [UInt8] = [5,0x5d,37,0,0xc5,0x30] + payload
        var decoder = RaceDecoder()
        try check(try decoder.append(report: report(Array(frame.prefix(13))), route: 128).isEmpty)
        let frames = try decoder.append(report: report(Array(frame.dropFirst(13))), route: 128)
        try check(frames.count == 1 && frames[0].command == 0x30c5 && frames[0].payload == payload)
        try check(try decoder.append(report: report(frame, route: 0), route: 128).isEmpty)
        let ack: [UInt8] = [5,0x5b,3,0,0xc4,0x30,0]
        try check(try decoder.append(report: report(ack + ack), route: 128).count == 2)
        for invalid: [UInt8] in [[0x14,60,128], [0x14,7,128,0], [0x15,0,128]] {
            do { _ = try decoder.append(report: invalid, route: 128); fatalError("Invalid HID accepted") } catch {}
        }
        let completedOperation = BluetoothOperation()
        try check(completedOperation.complete(.success([1,2,3])))
        try check(!completedOperation.complete(.success([9])))
        try check(try completedOperation.wait(timeout: 0) == [1,2,3])
        let timedOutOperation = BluetoothOperation()
        do { _ = try timedOutOperation.wait(timeout: 0); fatalError("Missing BLE response accepted") } catch {}
        try check(!timedOutOperation.complete(.success([9])))
        // BLE carries raw RACE bytes, including frames split across notifications.
        var ble = RaceDecoder()
        try check(ble.append(bytes: Array(frame.prefix(5))).isEmpty)
        try check(ble.append(bytes: Array(frame.dropFirst(5))).first?.payload == payload)
        try check(ble.append(bytes: ack + ack).count == 2)
        // A 512-byte API limit must not turn a long RACE request into ATT long writes.
        let longRequest = (0..<636).map { UInt8($0 % 256) }
        for limits in [(512,244),(512,20),(32,244)] {
            let chunks = try BluetoothTransport.chunks(longRequest,withResponseLimit:limits.0,shortWriteLimit:limits.1)
            try check(chunks.flatMap { Array($0) } == longRequest)
            try check(chunks.allSatisfy { !$0.isEmpty && $0.count <= min(59,limits.0,limits.1) })
        }
        do { _=try BluetoothTransport.chunks(longRequest,withResponseLimit:0,shortWriteLimit:20);fatalError("Invalid MTU accepted") } catch {}
        func endpoint(_ vendor: Int = 3725, _ product: Int, _ transport: String = "USB", _ page: Int = 0xff13, _ size: Int = 62, _ name: String = "AM Infinity .97") -> MouseInterface {
            MouseInterface(vendorID: vendor, productID: product, productName: name, transport: transport, usagePage: page, featureSize: size)
        }
        let dongle = endpoint(3725, 1795), usb = endpoint(3725, 2176)
        let bluetooth = endpoint(328, 0, "Bluetooth Low Energy", 12, 1)
        try check(try MouseInterface.select([dongle, bluetooth]) == 1)
        try check(try MouseInterface.select([bluetooth, dongle, usb]) == 2)
        try check(endpoint(13729, 53).connection == .usb)
        try check(endpoint(3725, 1795, "Bluetooth Low Energy").connection == nil)
        try check(endpoint(328, 0, "Bluetooth Low Energy", 12, 1, "Other mouse").connection == nil)
        try check(endpoint(3725, 2176, "USB", 1).connection == nil)
        try check(endpoint(3725, 2176, "USB", 0xff13, 64).connection == nil)
        try check(MouseConnection.usb.route == 0 && MouseConnection.bluetooth.route == 0 && MouseConnection.receiver.route == 128)
        for ambiguous in [[usb, usb], [bluetooth, bluetooth], [dongle, dongle], []] {
            do { _ = try MouseInterface.select(ambiguous); fatalError("Ambiguous/missing interface accepted") } catch {}
        }
        // AM Infinity 8K (AM30) discovery, checksums, battery, and DPI RMW tests
        let dock8K = MouseInterface(vendorID: 0x3151, productID: 0x5007, productName: "AM INFINITY 8K MOUSE", transport: "USB", usagePage: 0xFFFF, usage: 0x02, featureSize: 64)
        let wired8K = MouseInterface(vendorID: 0x3151, productID: 0x402A, productName: "AM INFINITY 8K MOUSE", transport: "USB", usagePage: 0xFFFF, usage: 0x02, featureSize: 64)
        let pointer8K = MouseInterface(vendorID: 0x3151, productID: 0x5007, productName: "AM INFINITY 8K MOUSE", transport: "USB", usagePage: 0x0001, usage: 0x02, featureSize: 0)
        try check(dock8K.connection == .receiver && dock8K.modelKind == .infinity8K)
        try check(wired8K.connection == .usb && wired8K.modelKind == .infinity8K)
        try check(pointer8K.connection == nil && pointer8K.modelKind == nil)
        try check(try MouseInterface.select([pointer8K, dock8K, wired8K]) == 2) // wired beats 2.4G dock
        // Format A/B/C checksum at byte 7 vs Format D (0x08) checksum at byte 8
        let d6Req = AM8KProtocol.formatA(0xD6)
        try check(d6Req.count == 64 && d6Req[0] == 0xD6 && d6Req[7] == 0x29)
        let dockLedReq = AM8KProtocol.formatD(effect: 3, speed: 4, brightness: 4, option: 8, r: 255, g: 255, b: 255)
        let expectedLedCksum = AM8KProtocol.checksum(dockLedReq[0...7])
        try check(dockLedReq[0] == 0x08 && dockLedReq[7] == 255 && dockLedReq[8] == expectedLedCksum && dockLedReq[9] == 0)
        // Live 0xF7 + 0xD6 battery fixture
        var f7Fixture = [UInt8](repeating: 0, count: 64)
        f7Fixture[2] = 0x25; f7Fixture[5] = 0x01; f7Fixture[6] = 0x02; f7Fixture[10] = 88
        var d6Fixture = [UInt8](repeating: 0, count: 64)
        d6Fixture[0] = 0xD6; d6Fixture[1] = 1; d6Fixture[2] = 1; d6Fixture[3] = 37
        let bat8K = try AM8KProtocol.parseBattery(dockStatus: f7Fixture, liveD6: d6Fixture)
        try check(bat8K.percent == 37 && bat8K.charging == true && bat8K.sparePercent == 88)
        // Live 0xD4 DPI fixture & 0x54 RMW round-trip
        let d4Fixture: [UInt8] = [
            0xd4, 0x00, 0x04, 0x08, 0x00, 0x00, 0x00, 0x2b,
            0x90, 0x01, 0x20, 0x03, 0xb0, 0x04, 0x40, 0x06, 0xf6, 0x09, 0x00, 0x19, 0x10, 0x27, 0x30, 0x75,
            0x90, 0x01, 0x20, 0x03, 0xb0, 0x04, 0x40, 0x06, 0xf6, 0x09, 0x00, 0x19, 0x10, 0x27, 0x30, 0x75,
            0xff, 0x00, 0x00, 0xff, 0x32, 0x00, 0xff, 0xff, 0x00, 0x00, 0xff, 0x00, 0x00, 0xff, 0xff, 0x00,
            0x00, 0xff, 0xff, 0x00, 0xff, 0xff, 0xff, 0xff
        ]
        let dpi8K = try AM8KProtocol.parseDPI(d4Fixture)
        try check(dpi8K.currentIndex == 4 && dpi8K.stageCount == 8 && dpi8K.current.x == 2550 && dpi8K.stages[7].x == 30000)
        let write54 = try AM8KProtocol.encodeDPIWrite(dpi8K, replacing: DPIStage(index: 1, x: 1000, y: 1200))
        try check(write54[0] == 0x54 && write54[7] == AM8KProtocol.checksum(write54[0...6]))
        try check(word(write54, 10) == 1000 && word(write54, 26) == 1200)
        try check(Array(write54[40..<64]) == Array(d4Fixture[40..<64])) // RGB preserved
        let expected8K = expectedPayload(dpi8K, replacing: DPIStage(index: 1, x: 1000, y: 1200))
        try check(expected8K[0] == 0xD4 && word(expected8K, 10) == 1000 && word(expected8K, 26) == 1200)
        print("PASS: real DPI/battery fixtures, all-stage restoration, malformed replies, fragmented replies, route isolation, multiple frames, BLE fragmentation, connection precedence, ambiguity, and AM Infinity 8K protocol")
    }
}
