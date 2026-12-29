import Foundation

enum Records {
  static let directory = URL(fileURLWithPath: "/private/var/run/com.VirtualNetworkAdapter.NetworkHelper", isDirectory: true)

  static func prepare() throws {
    if mkdir(directory.path, 0o700) != 0 && errno != EEXIST { throw Problem("Network service unavailable.") }
    var info = stat()
    guard lstat(directory.path, &info) == 0, info.st_uid == 0,
      info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o077 == 0
    else { throw Problem("Network service unavailable.") }
  }

  static func file(_ key: String) throws -> URL {
    let parts = key.components(separatedBy: ".")
    guard parts.count == 2, UInt32(parts[0]) != nil,
      parts[1] == "adapter" || UUID(uuidString: parts[1])?.uuidString == parts[1]
    else { throw Problem("Invalid device settings.") }
    return directory.appendingPathComponent(key)
  }

  static func read(_ key: String) throws -> Data? {
    let url = try file(key)
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    return try Data(contentsOf: url)
  }

  static func save(_ data: Data, _ key: String) throws {
    try data.write(to: file(key), options: .atomic)
  }
}

final class Session: NSObject, NetworkService {
  private static let queue = DispatchQueue(label: ServiceIdentity.label)
  let uid: uid_t

  init(uid: uid_t) { self.uid = uid }

  func perform(_ payload: Data, reply: @escaping (Data?, String?) -> Void) {
    Self.queue.async {
      do {
        var console = stat()
        guard self.uid > 0, stat("/dev/console", &console) == 0, console.st_uid == self.uid,
          payload.count <= 4096 else { throw Problem("Network service unavailable.") }
        let request = try JSONDecoder().decode(NetworkRequest.self, from: payload)
        try request.validate()
        try Records.prepare()
        var adapter = try self.apply(request)
        adapter?.storage = request.profile
        adapter?.managed = true
        reply(try JSONEncoder().encode(adapter), nil)
      } catch {
        reply(nil, error.localizedDescription)
      }
    }
  }

  private func apply(_ request: NetworkRequest) throws -> Adapter? {
    let prefix = String(uid) + "."
    let key = prefix + request.profile
    let current = try Adapter.load(key)
    if request.operation != .create {
      guard let current, current.index == request.index, current.ip == request.ip else {
        throw Problem("The adapter was changed.")
      }
      if request.operation == .remove {
        try current.remove()
        return nil
      }
    } else if let current {
      return current
    }
    let keys = try FileManager.default.contentsOfDirectory(atPath: Records.directory.path)
    let siblings = try keys.filter { $0.hasPrefix(prefix) && $0 != key }.compactMap { try Adapter.load($0) }
    if let current {
      guard let device = current.device else { throw Problem("The adapter was changed.") }
      try device.repair(current, siblings: siblings)
      return current
    }
    guard let port = try Port.available().first(where: { $0.name == request.interface }),
      port.dedicated == request.dedicated else { throw Problem("Invalid interface.") }
    guard !siblings.contains(where: {
      $0.endpoint?.host.lowercased() == request.host.lowercased() ||
      (request.dedicated && $0.device?.mac == request.mac)
    }) else { throw Problem("An active device already uses this name, MAC or IP address.") }
    if !port.dedicated {
      return try Adapter.createShared(request.ip, host: request.host, port: port, key: key)
    }
    let existing = siblings.first { $0.device?.uplink == port.name }
    return try Device.create(request.ip, request.host, port, mac: request.mac,
      automatic: request.dhcp, key: key, existing: existing)
  }
}

@main
final class NetworkHelper: NSObject, NSXPCListenerDelegate {
  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    connection.setCodeSigningRequirement(ServiceIdentity.requirement("com.VirtualNetworkAdapter"))
    connection.exportedInterface = NSXPCInterface(with: NetworkService.self)
    connection.exportedObject = Session(uid: connection.effectiveUserIdentifier)
    connection.resume()
    return true
  }

  static func main() {
    guard geteuid() == 0 else { exit(1) }
    umask(0o077)
    let delegate = NetworkHelper()
    let listener = NSXPCListener(machServiceName: ServiceIdentity.label)
    listener.setConnectionCodeSigningRequirement(ServiceIdentity.requirement("com.VirtualNetworkAdapter"))
    listener.delegate = delegate
    listener.resume()
    withExtendedLifetime((delegate, listener)) { dispatchMain() }
  }
}
