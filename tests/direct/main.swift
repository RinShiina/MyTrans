import Foundation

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
func snapshot(_ status: String, _ ip: String? = nil, _ router: String? = nil) -> Snapshot {
  Snapshot(status: status, ssid: nil, address: ip, router: router)
}
let idle = snapshot("idle")
let masked = snapshot("busy", "a", "g")
precondition(idle.canJoin(allowSwitch: false, station: false, group: group.name))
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
print("Direct group, ownership, switch policy and recovery checks passed")
