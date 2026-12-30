import Foundation

@objc(VNANetworkService)
protocol NetworkService {
  func perform(_ payload: Data, reply: @escaping (Data?, String?) -> Void)
}

enum ServiceIdentity {
  static let label = "com.VirtualNetworkAdapter.NetworkService"
  static func requirement(_ identifier: String) -> String {
    #"anchor apple generic and identifier "\#(identifier)" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "RYPSKH8HG5" and !(entitlement["com.apple.security.get-task-allow"] exists)"#
  }
}

struct NetworkRequest: Codable {
  enum Operation: String, Codable { case create, repair, remove }
  let operation: Operation
  let profile: String
  let index: UInt32
  let interface: String
  let host: String
  let mac: String
  let ip: String
  let dhcp: Bool
  let dedicated: Bool

  func validate() throws {
    guard profile == "adapter" || UUID(uuidString: profile)?.uuidString == profile else {
      throw Problem("Invalid device settings.")
    }
    if operation == .create {
      guard index == 0, Port.supported(interface), Device.validHost(host),
        !dedicated || Device.normalizedMAC(mac) == mac,
        dhcp ? (dedicated && ip.isEmpty) : Adapter.valid(ip)
      else { throw Problem("Invalid device settings.") }
    } else {
      guard index > 0, Adapter.valid(ip) else { throw Problem("Invalid device settings.") }
    }
  }
}
