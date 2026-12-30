import Foundation
@main struct FeatureTests {
 static func main() throws {
  precondition(ReleaseVersion("v1.10.0")! > ReleaseVersion("1.9.9")!)
  precondition(ReleaseVersion("V1.8.4") == ReleaseVersion("1.8.4"))
  for invalid in ["", "latest", "1.2", "1..2", "-1.2.3", "1.2.3 extra"] { precondition(ReleaseVersion(invalid) == nil) }
  let manifest = Data(#"{"data":[{"version":"V1.9.0","description":"old"},{"version":"V1.10.0","description":"new"},{"version":"bad"}]}"#.utf8)
  let driver = try OfficialUpdateService.parseDriver(manifest)
  precondition(driver.version == "V1.10.0")
  for id in 1...7 {
   let type = MouseControl(rawValue:id)!.defaultType
   let mapping = try KeyMapping.parse([0,UInt8(id),type], expectedID:id)
   precondition(mapping.type == type && mapping.params.isEmpty)
  }
  do { _ = try KeyMapping.parse([0,4,6,0], expectedID:4); fatalError("truncated shortcut accepted") } catch {}
  do { _ = try KeyMapping.parse([0,3,3], expectedID:4); fatalError("wrong physical key accepted") } catch {}
  let copy = MappingAction.all.first{$0.id == "copy"}!.mapping(for:.back)
  precondition(copy.type == 6 && copy.params == [0,0,6,8])
  let custom = try KeyMapping.parse([0,5,8,1,2,3,4], expectedID:5)
  let restored = try JSONDecoder().decode(KeyMapping.self,from:JSONEncoder().encode(custom))
  precondition(restored == custom)
  let baseline = MappingSnapshot(identity: 1, profile: 0, mappings: MouseControl.allCases.map { KeyMapping(keyID: $0.rawValue, type: $0.defaultType, params: []) })
  var frontDraft = MappingDraft(control: .forward, baseline: baseline)
  precondition(frontDraft.actionID == "forward" && frontDraft.proposed?.keyID == 4)
  frontDraft.actionID = "copy"
  let captured = frontDraft.proposed!
  let backDraft = MappingDraft(control: .back, baseline: baseline)
  precondition(backDraft.actionID == "back" && backDraft.proposed?.keyID == 5)
  precondition(captured.keyID == 4 && captured.params == [0,0,6,8])
  let unknownDraft = MappingDraft(control: .back, baseline: baseline.replacing(custom))
  precondition(unknownDraft.actionID == nil && unknownDraft.proposed == nil && unknownDraft.current == custom)
  // AM Infinity 8K keymap 0xD0 / 0x50 tests
  let d0Fixture: [UInt8] = [
   0x01,0x00,0xf0,0x00, 0x01,0x00,0xf1,0x00, 0x01,0x00,0xf2,0x00, 0x01,0x00,0xf4,0x00,
   0x01,0x00,0xf3,0x00, 0x14,0x00,0x00,0x00, 0x0a,0x05,0x00,0x00, 0x00,0x00,0x00,0x00,
   0x00,0x00,0x00,0x00, 0x00,0x00,0x00,0x00, 0x00,0x00,0x00,0x00, 0x00,0x00,0x00,0x00,
   0x01,0x00,0xf9,0x01, 0x01,0x00,0xf9,0xff, 0x01,0x00,0xf5,0x01, 0x01,0x00,0xf5,0xff
  ]
  let snap8K = try AM8KProtocol.parseKeymap(d0Fixture, identity: 99, profile: 0)
  precondition(snap8K.mappings.count == 7)
  for c in MouseControl.allCases {
   let m = snap8K.mappings.first { $0.keyID == c.rawValue }!
   precondition(m.type == c.defaultType && m.params.isEmpty)
  }
  let copyPkt = try AM8KProtocol.encodeChangeKey(profile: 0, mapping: copy) // back = controlID 5 -> am30KeyID 4
  precondition(copyPkt[0] == 0x50 && copyPkt[1] == 0 && copyPkt[2] == 4 && copyPkt[7] == AM8KProtocol.checksum(copyPkt[0...6]))
  precondition(Array(copyPkt[8..<12]) == [0x00, 0x00, 0xE3, 0x06])
  let redo = MappingAction.all.first { $0.id == "redo" }!.mapping(for: .forward)
  let redoPkt = try AM8KProtocol.encodeChangeKey(profile: 1, mapping: redo)
  precondition(Array(redoPkt[8..<12]) == [0x00, 0xE1, 0xE3, 0x1D])
  let volUp = MappingAction.all.first { $0.id == "volumeUp" }!.mapping(for: .scrollUp)
  let volPkt = try AM8KProtocol.encodeChangeKey(profile: 0, mapping: volUp)
  precondition(volPkt[2] == 14 && Array(volPkt[8..<12]) == [0x03, 0x00, 0xE9, 0x00])
  // Round-trip unknown/DPI/macro raw 4-byte actions losslessly
  let dpiCycle = try AM8KProtocol.decodeKeyAction([0x14, 0x00, 0x00, 0x00], controlID: 3)
  precondition(dpiCycle.type == 0xFE && dpiCycle.title == "DPI 循环（保留）")
  let dpiCycleEncoded = try AM8KProtocol.encodeKeyAction(dpiCycle)
  precondition(dpiCycleEncoded == [0x14, 0x00, 0x00, 0x00])
  print("PASS: per-control draft isolation, front/back action selection, immutable save target, unknown mapping preservation, and AM Infinity 8K keymap")
  print("PASS: numeric release ordering, invalid version rejection, driver manifest, seven real key fixtures, shortcut encoding, unknown mapping preservation")
 }
}
