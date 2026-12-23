import Foundation
import CoreWLAN

// Offline fixtures. No command, association, preferences or network query.
let group = Direct.Group(device: "en1", name: "DIRECT-1a-MyTrans-1a234567")
precondition(group.valid)
for name in ["", "DIRECT-1b-MyTrans-1a234567", group.name + "\n", group.name + "x",
  "DIRECT-1a-MyTrans-1a23456g", "DIRECT-1a-Other-1a234567"] {
  precondition(!Direct.Group(device: group.device, name: name).valid)
}
for device in ["en", "en0 ", "en0\n", "awdl0", "-en0"] {
  precondition(!Direct.Group(device: device, name: group.name).valid)
}
let listing = "Preferred networks on en1:\n\t"
precondition(group.preferred(in: listing + group.name + "\n") == true)
precondition(group.preferred(in: listing + "A\n\t" + group.name + "B\n") == false)
for output in ["", "Preferred networks on en11:", listing + "<redacted>", listing + "** Error"] {
  precondition(group.preferred(in: output) == nil)
}
let encoded = try! JSONEncoder().encode(group)
precondition(Set((try! JSONSerialization.jsonObject(with: encoded) as! [String: String]).keys)
  == Set(["device", "name"]))

typealias Snapshot = Direct.Network
func classify(_ mode: CWInterfaceMode = .none, active: Bool? = false, power: Bool = true,
              ssid: Data? = nil, ip: String? = nil, router: String? = nil) -> Snapshot {
  Snapshot.classify(power: power, mode: mode, active: active, ssid: ssid,
                    address: ip, router: router)
}
// The last scan channel is deliberately not a signal of association.
precondition(classify().status == "idle")
precondition(classify(power: false).status == "off")
precondition(classify(active: nil).status == "unknown")
precondition(classify(active: true).status == "busy")
precondition(classify(.station).status == "busy")
precondition(classify(.station, active: nil).status == "busy")
precondition(classify(ssid: Data("network".utf8)).status == "busy")
precondition(classify(ip: "192.0.2.2").status == "busy")
precondition(classify(router: "192.0.2.1").status == "busy")
for ip in ["169.254.2.3", "0.0.0.0"] {
  let down = classify(ssid: Data(), ip: ip, router: "0.0.0.0")
  precondition(down.status == "idle" && down.address == nil)
  precondition(down.canJoin(allowSwitch: false, station: false, group: group.name))
  precondition(classify(.station, ip: ip).status == "busy")
  precondition(classify(active: nil, ip: ip).status == "unknown")
  precondition(classify(active: true, ip: ip).status == "busy")
}

func snapshot(_ status: String, _ ip: String? = nil, _ router: String? = nil) -> Snapshot {
  Snapshot(status: status, ssid: nil, address: ip, router: router)
}
let idle = snapshot("idle")
let masked = snapshot("busy", "a", "g")
precondition(idle.canJoin(allowSwitch: false, station: false, group: group.name))
precondition(!idle.canJoin(allowSwitch: false, station: true, group: group.name))
precondition(!idle.mayRetry(idle, station: true))
precondition(!masked.canJoin(allowSwitch: false, station: true, group: group.name))
precondition(!masked.canJoin(allowSwitch: true, station: false, group: group.name))
precondition(masked.canJoin(allowSwitch: true, station: true, group: group.name))
precondition(!idle.matches(masked))
precondition(masked.matches(snapshot("busy", "a", "g")))
precondition(!masked.matches(snapshot("busy", "a", "other")))
precondition(!masked.matches(snapshot("busy", "b", "g")))
for state in ["off", "busy", "unknown"] {
  precondition(!snapshot(state).canJoin(allowSwitch: true, station: true, group: group.name))
}
let same = Snapshot(status: "busy", ssid: Data(group.name.utf8), address: nil, router: nil)
precondition(!same.canJoin(allowSwitch: true, station: true, group: group.name))
precondition(masked.mayRetry(masked, station: true))
precondition(masked.mayRetry(idle, station: false))
precondition(!idle.mayRetry(masked, station: true))
precondition(!masked.mayRetry(masked, station: false))
precondition(!masked.mayRetry(snapshot("busy", "a", "other"), station: true))
precondition(!masked.mayRetry(snapshot("unknown"), station: false))

func ready(_ now: Snapshot, station: Bool = true, accepted: Bool = true,
           ipv4Only: Bool = false, gateway: String? = "phone") -> Bool {
  now.ready(after: masked, name: group.name, station: station, accepted: accepted,
            ipv4Only: ipv4Only, gateway: gateway)
}
// Returning zero before switching to the target does not make the old route usable.
precondition(!ready(masked))
precondition(!ready(snapshot("busy", "a")))
let staleLease = Snapshot(status: "busy", ssid: same.ssid, address: "a", router: "g")
precondition(ready(staleLease))
precondition(!ready(staleLease, ipv4Only: true))
precondition(ready(snapshot("busy", "a", "phone"), ipv4Only: true))
precondition(!ready(idle))
precondition(!ready(snapshot("busy", "new"), station: false))
precondition(!ready(snapshot("busy", "new"), accepted: false))
precondition(ready(snapshot("busy", "new", "phone"), accepted: false))
precondition(ready(snapshot("busy", "new"), ipv4Only: true, gateway: nil))
precondition(!ready(snapshot("busy"), ipv4Only: true))
precondition(!ready(snapshot("busy", "169.254.1.1"), ipv4Only: true))
precondition(ready(same, accepted: false))
precondition(!ready(same, ipv4Only: true))
precondition(!ready(Snapshot(status: "busy", ssid: Data("other".utf8), address: "b", router: "g")))

typealias Reply = Direct.JoinReply
precondition(Reply(nil) == .interrupted)
precondition(Reply("") == .accepted)
precondition(Reply("Could not find network") == .missing)
precondition(Reply("Failed to join") == .failed)
precondition(Reply("error permission denied") == .denied)
precondition(Reply("未找到该网络") == .missing)
precondition(Reply("无法加入") == .failed)
print("Direct group, ownership, switch policy and recovery checks passed")
