import Darwin
import Foundation

struct Problem: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

struct Adapter: Codable {
  let name: String
  let ip: String
  let index: UInt32
  let boot: String
  var device: Device? = nil
  var sharedHost: String? = nil
  var managed: Bool? = nil

  struct Endpoint: Equatable {
    let host: String
    let uplink: String
    let mac: String?
    let ip: String
  }

  var endpoint: Endpoint? {
    if let device {
      return Endpoint(host: device.host, uplink: device.uplink, mac: device.mac, ip: ip)
    }
    guard lan, let sharedHost, Device.validHost(sharedHost) else { return nil }
    return Endpoint(host: sharedHost, uplink: name, mac: nil, ip: ip)
  }

  static func valid(_ ip: String) -> Bool {
    let parts = ip.components(separatedBy: ".")
    let bytes = parts.compactMap { UInt8($0) }
    guard bytes.count == 4, bytes.map({ String($0) }) == parts else { return false }
    return (1...223).contains(bytes[0]) && bytes[0] != 127
  }

  static func addresses(on name: String? = nil) throws -> [String] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0 else { throw Problem("Network status unknown.") }
    defer { freeifaddrs(head) }
    var result = [String]()
    var current = head
    while let item = current?.pointee {
      current = item.ifa_next
      if let name, String(cString: item.ifa_name) != name { continue }
      guard let addr = item.ifa_addr, addr.pointee.sa_family == AF_INET else { continue }
      var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
      guard
        getnameinfo(
          addr, socklen_t(addr.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST)
          == 0
      else { throw Problem("Unknown IP address.") }
      result.append(String(cString: buf))
    }
    return result
  }

  static func run(_ path: String, _ args: [String], separateErrors: Bool = false) throws -> String {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = args
    let pipe = Pipe()
    task.standardOutput = pipe
    task.standardError = separateErrors ? FileHandle.standardError : pipe
    try task.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    task.waitUntilExit()
    guard task.terminationStatus == 0 else {
      for reason in [
        "DHCP is unavailable.", "Invalid DHCP address.", "DHCP request rejected.", "No response from the DHCP server.",
        "The interface already belongs to a bridge.", "This MAC address is already in use on this Mac.",
        "Ethernet already belongs to a bridge.",
      ] {
        if output.contains(reason) { throw Problem(reason) }
      }
      throw Problem(output.contains("(-128)") ? "Operation cancelled." : output)
    }
    return output
  }

  static func admin(_ command: String) throws -> String {
    #if NETWORK_HELPER
    guard geteuid() == 0 else { throw Problem("Network service unavailable.") }
    return try run("/bin/sh", ["-c", command], separateErrors: true)
    #else
    let script =
      "on run argv\ndo shell script (item 1 of argv) with administrator privileges\nend run"
    return try run("/usr/bin/osascript", ["-e", script, command])
    #endif
  }

  static func session() throws -> String {
    try run("/usr/sbin/sysctl", ["-n", "kern.bootsessionuuid"])
  }

  static func safeName(_ value: String) -> Bool {
    value.range(of: #"\Afeth[0-9]+\z"#, options: .regularExpression) != nil
  }

  var storage: String? = nil
  var key: String { storage ?? "adapter" }

  static func load(_ key: String = "adapter") throws -> Adapter? {
    #if NETWORK_HELPER
    guard let data = try Records.read(key) else { return nil }
    #else
    guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
    #endif
    let a = try JSONDecoder().decode(Adapter.self, from: data)
    guard a.key == key, valid(a.ip), safeName(a.name) || a.lan, a.index != 0, a.index == if_nametoindex(a.name),
      try session() == a.boot
    else { return nil }
    if let d = a.device {
      guard safeName(a.name), d.valid, d.peer != a.name,
        try d.matches(a)
      else { throw Problem("The device connection was changed outside the app.") }
    }
    if a.lan {
      let ips = try addresses(on: a.name)
      guard ips.contains(a.ip) else { return nil }
      guard ips.first != a.ip else {
        throw Problem("This IP is now the primary address and is protected.")
      }
      return a
    }
    guard try addresses(on: a.name) == [a.ip] else {
      throw Problem(
        "The configuration of %@ was changed outside the app. Check the adapter.")
    }
    return a
  }

  func remove() throws {
    guard let a = try Self.load(key), a.name == name, a.ip == ip, a.index == index else {
      throw Problem("The adapter was changed.")
    }
    if let d = a.device {
      try d.destroy(a)
    } else if lan {
      _ = try Self.admin(
        """
        /sbin/ifconfig \(name) | /usr/bin/awk '$1 == "inet" { count++ ; if (count > 1 && $2 == "\(ip)" && $4 == "0xffffffff") found=1 } END { exit !found }' && /sbin/ifconfig \(name) inet \(ip) -alias
        """)
    } else {
      _ = try Self.admin(
        """
        /sbin/ifconfig \(name) | /usr/bin/grep -Fq 'inet \(ip) netmask 0xffffffff' && /sbin/ifconfig \(name) destroy
        """)
    }
    #if NETWORK_HELPER
    try FileManager.default.removeItem(at: Records.file(key))
    #else
    UserDefaults.standard.removeObject(forKey: key)
    #endif
  }
}

struct Port: Hashable {
  let name: String
  let primary: String
  let mask: UInt32

  var ipPlaceholder: String {
    primary.split(separator: ".").dropLast().joined(separator: ".") + ".x"
  }

  static func allowed(_ name: String) -> Bool {
    name.range(of: #"\Aen[0-9]+\z"#, options: .regularExpression) != nil
  }

  func accepts(_ ip: String) -> Bool {
    guard Adapter.valid(ip), Adapter.valid(primary), ip != primary,
      mask > 0, mask < 0xffff_fffe, (~mask & (~mask &+ 1)) == 0
    else { return false }
    let value = UInt32(bigEndian: inet_addr(ip))
    let network = UInt32(bigEndian: inet_addr(primary)) & mask
    return value & mask == network && value != network && value != network | ~mask
  }

  var kind: String = "Ethernet"
  var dedicated: Bool = true

  static func supported(_ name: String) -> Bool {
    name.range(of: #"\A(en|bridge|vlan|bond)[0-9]+\z"#, options: .regularExpression) != nil
  }

  static func available() throws -> [Port] {
    let info = try Adapter.run("/sbin/ifconfig", ["-a"])
    let hardware = (try? Adapter.run("/usr/sbin/networksetup", ["-listallhardwareports"])) ?? ""
    return parse(info, hardware: hardware)
  }

  static func parse(_ info: String, hardware: String) -> [Port] {
    var labels = [String: String]()
    var label = ""
    for line in hardware.split(separator: "\n") {
      if line.hasPrefix("Hardware Port: ") { label = String(line.dropFirst(15)) }
      if line.hasPrefix("Device: ") { labels[String(line.dropFirst(8))] = label }
    }
    var groups = [[String]]()
    for line in info.split(separator: "\n") {
      if !line.hasPrefix("\t") && line.contains(": flags=") {
        groups.append([String(line)])
      } else if !groups.isEmpty {
        groups[groups.count - 1].append(line.trimmingCharacters(in: .whitespaces))
      }
    }
    return groups.compactMap { lines -> Port? in
      guard let name = lines[0].split(separator: ":").first.map(String.init),
        supported(name), lines[0].contains("<UP,"), lines.contains("status: active"),
        let row = lines.first(where: { $0.hasPrefix("inet ") })
      else { return nil }
      let fields = row.split(whereSeparator: \.isWhitespace)
      guard fields.count >= 4, let mask = UInt32(fields[3].dropFirst(2), radix: 16),
        mask > 0, mask < 0xffff_fffe
      else { return nil }
      let wired =
        allowed(name) && labels[name] != "Wi-Fi"
        && lines.contains {
          $0.hasPrefix("media:") && $0.contains("base") && !$0.contains("802.11")
        }
      let kind =
        labels[name]
        ?? (name.hasPrefix("bridge") ? "Bridge" : name.hasPrefix("vlan") ? "VLAN" : "LAN")
      return Port(name: name, primary: String(fields[1]), mask: mask, kind: kind, dedicated: wired)
    }.sorted { $0.dedicated && !$1.dedicated }
  }
}

extension Adapter {
  var lan: Bool { Port.supported(name) }

  static func createShared(_ ip: String, host: String, port: Port, key: String = "adapter") throws -> Adapter {
    guard Port.supported(port.name), !port.dedicated, Device.validHost(host), port.accepts(ip),
      try Port.available().contains(port), try !addresses().contains(ip)
    else { throw Problem("Check the interface, device name and available IP address.") }
    if let route = try? run("/sbin/route", ["-n", "get", "-ifscope", port.name, "default"]),
      route.split(separator: "\n").contains(where: {
        $0.split(whereSeparator: \.isWhitespace) == ["gateway:", Substring(ip)]
      })
    {
      throw Problem("This IP belongs to the router.")
    }
    let a = Adapter(
      name: port.name, ip: ip, index: if_nametoindex(port.name), boot: try session(),
      sharedHost: host, storage: key)
    guard a.index != 0 else { throw Problem("Invalid interface.") }
    let data = try JSONEncoder().encode(a)
    _ = try admin(
      """
      set -e
      export PATH=/sbin:/usr/sbin:/bin:/usr/bin
      ifconfig \(port.name) | grep -Fq 'inet \(port.primary) netmask 0x\(String(port.mask,radix:16)) '
      if ifconfig -a | grep -Fq 'inet \(ip) '; then exit 1; fi
      ifconfig \(port.name) inet \(ip) netmask 255.255.255.255 alias
      ifconfig \(port.name) | grep -Fq 'inet \(ip) netmask 0xffffffff'
      """)
    #if NETWORK_HELPER
    do { try Records.save(data, key) } catch {
      _ = try? admin("/sbin/ifconfig \(port.name) inet \(ip) -alias")
      throw error
    }
    #else
    UserDefaults.standard.set(data, forKey: key)
    #endif
    return a
  }
}

struct Device: Codable, Equatable {
  let host: String
  let uplink: String
  let bridge: String
  let peer: String
  let mac: String
  var leaseID: String? = nil

  static func validHost(_ label: String) -> Bool {
    label.range(
      of: #"\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\z"#, options: .regularExpression) != nil
  }

  var valid: Bool {
    (leaseID.map { UUID(uuidString:$0) != nil } ?? true) && Self.validHost(host) && Port.allowed(uplink) && Adapter.safeName(peer)
      && bridge.range(of: #"\Abridge[0-9]+\z"#, options: .regularExpression) != nil
      && Self.normalizedMAC(mac) == mac
  }

  static func ethernet(_ port: Port) -> Bool {
    guard port.dedicated, Port.allowed(port.name),
      let info = try? Adapter.run("/sbin/ifconfig", [port.name])
    else {
      return false
    }
    return info.contains("base") && !info.contains("802.11")
  }

  func matches(_ a: Adapter) throws -> Bool {
    let link = try Adapter.run("/sbin/ifconfig", [a.name])
    if missing { return matchesEndpoint(link) }
    let info = try Adapter.run("/sbin/ifconfig", [bridge])
    return matches(link: link, info: info)
  }

  func matches(link: String, info: String) -> Bool {
    let members = values("member:", in: info)
    return matchesEndpoint(link) && members.contains(peer) && members.contains(uplink)
      && members.allSatisfy { $0 == uplink || Adapter.safeName($0) }
  }

  private func values(_ key: String, in text: String) -> [String] {
    text.split(separator: "\n").compactMap { line in
      let fields = line.split(whereSeparator: \.isWhitespace)
      guard fields.count >= 2, fields[0] == key else { return nil }
      return String(fields[1])
    }
  }

  func matchesEndpoint(_ link: String) -> Bool {
    let addresses = values("ether", in: link)
    return (addresses == [mac] || addresses == ["02:00:00:00:00:00"])
      && values("peer:", in: link) == [peer]

  }

  var missing: Bool { if_nametoindex(bridge) == 0 }

  func repair(_ a: Adapter, siblings: [Adapter] = []) throws {
    guard valid, missing, Adapter.safeName(a.name), Adapter.valid(a.ip),
      let current = try Adapter.load(a.key), current.device == self, current.index == a.index,
      current.name == a.name, current.ip == a.ip,
      let port = try Port.available().first(where: { $0.name == uplink }),
      Self.ethernet(port), port.accepts(a.ip)
    else { throw Problem("Check Ethernet and the subnet before repairing.") }
    var checks = ""
    var links = ""
    var routes = ""
    for item in [a] + siblings where item.device?.bridge == bridge {
      guard let d = item.device, d.valid, d.uplink == uplink,
        let live = try Adapter.load(item.key), live.device == d, live.name == item.name,
        live.index == item.index, live.ip == item.ip else { throw Problem("The adapter was changed.") }
      let routing = try LANRouting.resolve(port, item.ip)
      checks += """
        ifconfig \(item.name) | grep -Fq 'ether \(d.mac)'
        ifconfig \(item.name) | grep -Fq 'inet \(item.ip) netmask 0xffffffff'
        ifconfig \(d.peer) | awk '$1=="peer:" && $2=="\(item.name)" {ok=1} END {exit !ok}'

        """
      links += "ifconfig \(d.peer) up\nifconfig \(bridge) addm \(d.peer)\n"
      routes += "n=\(item.name)\n" + (item.storage == nil ? routing.setup.replacingOccurrences(of: ".$n", with: "") : routing.setup) + "\n"
    }
    _ = try Adapter.admin(
      """
      set -e
      export PATH=/sbin:/usr/sbin:/bin:/usr/bin
      \(checks)
      ifconfig \(uplink) | grep -Fq 'inet \(port.primary) netmask 0x\(String(port.mask,radix:16)) '
      if ifconfig -a | awk '$1=="member:" && ($2=="\(uplink)" || $2=="\(peer)") {found=1} END {exit !found}'; then echo 'The interface already belongs to a bridge.' >&2; exit 1; fi
      ifconfig \(bridge) create
      trap 'ifconfig \(bridge) destroy' EXIT
      \(links)
      ifconfig \(bridge) addm \(uplink) up
      \(routes)
      trap - EXIT
      """)
    guard !missing, try matches(a) else { throw Problem("Could not verify the bridge.") }
  }

  static func normalizedMAC(_ input: String) -> String? {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .replacingOccurrences(of: "-", with: ":")
    guard value != "02:00:00:00:00:00",
      value.range(of: #"\A[0-9a-f][26ae](:[0-9a-f]{2}){5}\z"#, options: .regularExpression) != nil
    else { return nil }
    return value
  }

  static func randomMAC() -> String {
    "02" + (0..<5).map { _ in String(format: ":%02x", UInt8.random(in: 0...255)) }.joined()
  }

  static func checkAvailable(_ value: String) -> String {
    """
    if ifconfig -a | grep -Fiq 'ether \(value)'; then echo 'This MAC address is already in use on this Mac.' >&2; exit 1; fi
    """
  }

  static func create(_ ip: String, _ host: String, _ port: Port, mac input: String, automatic:Bool = false, key: String = "adapter", existing: Adapter? = nil) throws -> Adapter {
    guard let mac = normalizedMAC(input), validHost(host), ethernet(port),
      try Port.available().contains(port), try (automatic || (port.accepts(ip) && !Adapter.addresses().contains(ip)))
    else { throw Problem("Check the MAC address, device name, Ethernet connection and available IP address.") }
    var bridge = ""
    if let existing {
      guard let d = existing.device, d.uplink == port.name, !d.missing,
        let live = try Adapter.load(existing.key), live.device == d, live.index == existing.index,
        existing.storage != nil else { throw Problem("Remove and recreate the original device once before sharing its bridge.") }
      bridge = d.bridge
    }
    let boot = try Adapter.session()
    let leaseID = automatic ? UUID().uuidString : nil
    let configure:String
    if let leaseID {
      #if NETWORK_HELPER
      configure = """
        ifconfig "$n" up
        mkdir -m 700 \(LeaseClient.folder(leaseID))
        ip=pending
        """
      #else
      configure = try LeaseClient.launch(leaseID,host:host,mac:mac,uplink:port.name)
      #endif
    } else {
      let routing = try LANRouting.resolve(port,ip)
      configure = """
        ip=\(ip)
        ifconfig "$n" inet \(ip) netmask 255.255.255.255 up
        ifconfig "$n" | grep -Fq 'inet \(ip) netmask 0xffffffff'
        \(routing.setup)
        """
    }
    let result = try Adapter.admin(
      """
      set -e
      export PATH=/sbin:/usr/sbin:/bin:/usr/bin
      ifconfig \(port.name) | grep -Fq 'inet \(port.primary) netmask 0x\(String(port.mask,radix:16)) '
      shared='\(bridge)'
      if [ -n "$shared" ]; then
        ifconfig "$shared" | awk '$1=="member:" && $2=="\(port.name)" {ok=1} END {exit !ok}'
      elif ifconfig -a | grep -Fq 'member: \(port.name) '; then echo 'Ethernet already belongs to a bridge.' >&2; exit 1; fi
      \(Self.checkAvailable(mac))
      n=$(ifconfig feth create)
      p=''
      b=''
      cleanup() {
          set +e
          if [ -n "$b" ] && [ -z "$shared" ]; then ifconfig "$b" destroy; fi
          if [ -n "$p" ]; then ifconfig "$p" destroy; fi
          ifconfig "$n" destroy
      }
      trap cleanup EXIT
      p=$(ifconfig feth create)
      b="$shared"
      if [ -z "$b" ]; then b=$(ifconfig bridge create); fi
      ifconfig "$n" ether \(mac)
      ifconfig "$n" | grep -Fq 'ether \(mac)'
      ifconfig "$n" peer "$p"
      ifconfig "$p" up
      ifconfig "$b" addm "$p" up
      if [ -z "$shared" ]; then ifconfig "$b" addm \(port.name) up; fi
      \(configure)
      trap - EXIT
      echo "$n $p $b $ip"
      """
    ).split(separator: " ").map(String.init)
    guard result.count == 4, Adapter.safeName(result[0]) else {
      throw Problem("Unexpected response from ifconfig.")
    }
    let d = Device(host: host, uplink: port.name, bridge: result[2], peer: result[1], mac: mac,leaseID:leaseID)
    guard d.valid else { throw Problem("Invalid device settings.") }
    var assigned = result[3]
    #if NETWORK_HELPER
    if let leaseID {
      do {
        assigned = try LeaseClient.acquire(["NetworkHelper","--lease",result[0],d.peer,d.bridge,port.name,host,mac,leaseID])
      } catch {
        _ = try? Adapter.admin("""
          export PATH=/sbin:/usr/sbin:/bin:/usr/bin
          n=\(result[0])
          \(LANRouting.remove)
          ifconfig \(d.bridge) deletem \(d.peer)
          \(bridge.isEmpty ? "ifconfig \(d.bridge) destroy" : "")
          ifconfig \(d.peer) destroy
          ifconfig \(result[0]) destroy
          """)
        try? FileManager.default.removeItem(atPath: LeaseClient.folder(leaseID))
        throw error
      }
    }
    #endif
    guard port.accepts(assigned) else { throw Problem("Invalid DHCP address.") }
    let a = Adapter(
      name: result[0], ip: assigned, index: if_nametoindex(result[0]), boot: boot, device: d, storage: key)
    #if NETWORK_HELPER
    do { try Records.save(JSONEncoder().encode(a), key) } catch {
      try? d.destroy(a)
      throw error
    }
    #else
    UserDefaults.standard.set(try JSONEncoder().encode(a), forKey: key)
    #endif
    return a
  }

  func destroy(_ a: Adapter) throws {
    guard valid, Adapter.safeName(a.name), Adapter.valid(a.ip), a.device == self else {
      throw Problem("Unknown device.")
    }
    _ = try Adapter.admin(removalScript(a, notify:true))
  }

  func removalScript(_ a:Adapter, notify:Bool = false) -> String {
    var stop = ""
    if notify, let leaseID, UUID(uuidString:leaseID) != nil {
      stop = """
        dir=\(LeaseClient.folder(leaseID))
        if [ -d "$dir" ]; then
          touch "$dir/stop"
          count=0
          while [ -d "$dir" ] && [ "$count" -lt 20 ]; do sleep 0.1; count=$((count+1)); done
        fi
        """
    }
    return """
      set -e
      export PATH=/sbin:/usr/sbin:/bin:/usr/bin
      ifconfig \(a.name) | grep -Fq 'ether \(mac)'
      ifconfig \(a.name) | awk '$1=="peer:" && $2=="\(peer)" {ok=1} END {exit !ok}'
      ifconfig \(a.name) | grep -Fq 'inet \(a.ip) netmask 0xffffffff'
      ifconfig \(bridge) | awk '$1=="member:" {if ($2=="\(peer)" || $2=="\(uplink)") ok++; else if ($2 !~ /^feth[0-9]+$/) bad=1} END {exit !(ok==2 && !bad)}'
      \(stop)
      n=\(a.name)
      \(a.storage == nil ? LANRouting.legacyRemove : LANRouting.remove)
      ifconfig \(bridge) deletem \(peer)
      if ifconfig \(bridge) | awk '$1=="member:" {n++; if ($2=="\(uplink)") ok=1} END {exit !(n==1 && ok)}'; then
        ifconfig \(bridge) destroy
      fi
      ifconfig \(peer) destroy
      ifconfig \(a.name) destroy
      """
  }
}

struct RepairPolicy {
  private(set) var attempted = false

  mutating func shouldRepair(missing: Bool, ready: Bool) -> Bool {
    if !missing { attempted = false }
    guard missing, ready, !attempted else { return false }
    attempted = true
    return true
  }

  mutating func markAttempt() {
    attempted = true
  }
}

struct LANRouting: Equatable {
  let port: Port
  let ip: String
  let gateway: String
  let network: String

  init(port: Port, ip: String, gateway: String) throws {
    guard Port.allowed(port.name), port.accepts(ip), port.accepts(gateway), ip != gateway else {
      throw Problem("The LAN device requires an IPv4 router on the same subnet.")
    }
    self.port = port
    self.ip = ip
    self.gateway = gateway
    let base = UInt32(bigEndian: inet_addr(ip)) & port.mask
    network =
      [24, 16, 8, 0].map { String((base >> $0) & 255) }.joined(separator: ".")
      + "/\(port.mask.nonzeroBitCount)"
  }

  static func resolve(_ port: Port, _ ip: String) throws -> LANRouting {
    guard Port.allowed(port.name) else { throw Problem("Invalid interface.") }
    let info = try Adapter.run("/sbin/route", ["-n", "get", "-ifscope", port.name, "default"])
    let fields = info.split(whereSeparator: \.isWhitespace)
    guard let i = fields.firstIndex(of: "gateway:"), i + 1 < fields.count else {
      throw Problem("No IPv4 router found.")
    }
    return try LANRouting(port: port, ip: ip, gateway: String(fields[i + 1]))
  }

  static let environment = """
    anchor=com.apple/000.VirtualNetworkAdapter.$n
    state=/var/run/local.keepcool.VirtualNetworkAdapter.$n
    umask 077
    """

  static let remove = """
    \(environment)
    if [ -s "$state/token" ]; then
      pfctl -a "$anchor" -F rules
      pfctl -X "$(cat "$state/token")"
      rm -f "$state/token"
    fi
    """

  static let legacyRemove = remove.replacingOccurrences(of: ".$n", with: "")

  var setup: String {
    """
    \(Self.environment)
    pfctl -sr 2>/dev/null | grep -q '^anchor "com.apple/\\*"'
    if ! route -n get -ifscope "$n" \(gateway) 2>/dev/null | grep -q "interface: $n$"; then
      route -n add -net \(network) -ifscope "$n" -interface "$n" >/dev/null
    fi
    route -n get -ifscope "$n" \(gateway) | grep -q "interface: $n$"
    mkdir -p "$state"
    created=0
    if [ ! -s "$state/token" ]; then
      result=$(pfctl -E 2>&1)
      echo "$result" | awk '/Token/ {print $NF}' > "$state/token"
      test -s "$state/token"
      created=1
    fi
    if ! printf '%s\\n' "pass out on \(port.name) route-to ($n \(gateway)) inet from \(ip) to ! \(network) flags any no state" "pass out on \(port.name) route-to $n inet from \(ip) to \(network) flags any no state" | pfctl -a "$anchor" -f -; then
      if [ "$created" = 1 ]; then
        pfctl -X "$(cat "$state/token")"
        rm -f "$state/token"
      fi
      exit 1
    fi
    """
  }

  func ping(_ a: Adapter) throws {
    guard Adapter.safeName(a.name), a.ip == ip, a.device?.uplink == port.name,
      a.index == if_nametoindex(a.name), a.device?.missing == false,
      try Adapter.addresses(on: a.name) == [ip]
    else { throw Problem("LAN device unavailable.") }
    _ = try Adapter.run(
      "/sbin/ping", ["-n", "-q", "-c", "1", "-W", "1500", "-b", a.name, "-S", ip, gateway])
  }
}

struct MACPreference {
  let defaults: UserDefaults
  private let key = "virtualDeviceMAC"

  func load() -> String {
    if let saved = defaults.string(forKey: key), let value = Device.normalizedMAC(saved) {
      return value
    }
    let previous = defaults.data(forKey: "adapter").flatMap {
      try? JSONDecoder().decode(Adapter.self, from: $0)
    }
    let value = previous?.device.flatMap { Device.normalizedMAC($0.mac) } ?? Device.randomMAC()
    save(value)
    return value
  }

  func save(_ input: String) {
    guard let value = Device.normalizedMAC(input) else { return }
    defaults.set(value, forKey: key)
  }
}
