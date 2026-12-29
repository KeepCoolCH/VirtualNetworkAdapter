import Darwin
import Foundation

struct DHCP {
  let host: String
  let mac: [UInt8]
  let xid: [UInt8]
  static let broadcast = [UInt8](repeating:255,count:6)
  static let zero = [UInt8](repeating:0,count:4)
  static let cookie: [UInt8] = [99,130,83,99]

  init(host:String, mac:String) throws {
    guard Device.validHost(host), Device.normalizedMAC(mac) == mac else { throw Problem("Invalid device settings.") }
    self.host = host
    self.mac = mac.split(separator:":").compactMap { UInt8($0,radix:16) }
    xid = (0..<4).map { _ in UInt8.random(in:0...255) }
  }

  struct Lease {
    let ip: [UInt8]
    let server: [UInt8]
    let nextHop: [UInt8]
    let seconds: UInt32
    var address: String { ip.map(String.init).joined(separator:".") }
  }

  static func word(_ value:Int) -> [UInt8] { [UInt8(value >> 8),UInt8(value & 255)] }

  func frame(_ type:UInt8, lease:Lease? = nil, renewing:Bool = false, rebind:Bool = false) -> [UInt8] {
    let direct = renewing && !rebind
    let source = renewing ? lease?.ip ?? Self.zero : Self.zero
    let destination = direct ? lease!.server : [255,255,255,255]
    var data = [UInt8](repeating:0,count:236)
    data[0...2] = [1,1,6]
    data[4..<8] = xid[...]
    data[10] = renewing ? 0 : 128
    data[12..<16] = source[...]
    data[28..<34] = mac[...]
    data += Self.cookie
    data += [53,1,type,61,7,1] + mac
    data += [12,UInt8(host.utf8.count)] + Array(host.utf8)
    if let lease, !renewing || type == 7 {
      if type == 3 { data += [50,4] + lease.ip }
      data += [54,4] + lease.server
    }
    if type != 7 { data += [55,5,1,3,51,58,59] }
    data.append(255)
    while data.count < 300 { data.append(0) }
    var ip:[UInt8] = [69,0] + Self.word(data.count+28)
    ip += [0,0,0,0,64,17,0,0]
    ip += source
    ip += destination
    var sum = 0
    for i in stride(from:0,to:20,by:2) { sum += Int(ip[i])*256 + Int(ip[i+1]) }
    while sum > 65535 {sum = (sum & 65535) + (sum >> 16)}
    ip[10..<12] = Self.word(65535-sum)[...]
    var frame = direct ? lease!.nextHop : Self.broadcast
    frame += mac
    frame += [8,0] + ip
    frame += [0,68,0,67] + Self.word(data.count+8)
    frame += [0,0] + data
    return frame
  }

  func parse(_ bytes:[UInt8], expecting:UInt8, prior:Lease? = nil, rebind:Bool = false) throws -> Lease? {
    guard bytes.count >= 282, bytes[12...13] == [8,0], bytes[14] >> 4 == 4, bytes[23] == 17,
      bytes[20] & 63 == 0, bytes[21] == 0 else { return nil }
    let udp = 14 + Int(bytes[14] & 15)*4
    let base = udp+8
    guard udp >= 34, bytes.count >= base+240, bytes[udp..<udp+4] == [0,67,0,68] else { return nil }
    let end = udp + Int(bytes[udp+4])*256 + Int(bytes[udp+5])
    guard end <= bytes.count, end > base+240, bytes[base..<base+3] == [2,1,6],
      bytes[base+4..<base+8].elementsEqual(xid), bytes[base+28..<base+34].elementsEqual(mac),
      bytes[base+236..<base+240].elementsEqual(Self.cookie) else { return nil }
    var i = base+240
    var options = [UInt8:[UInt8]]()
    while i < end {
      let key = bytes[i]
      i += 1
      if key == 255 { break }
      if key == 0 { continue }
      guard i < end else { return nil }
      let length = Int(bytes[i])
      i += 1
      guard i+length <= end else { return nil }
      options[key] = Array(bytes[i..<i+length])
      i += length
    }
    guard let server = options[54], server.count == 4, Adapter.valid(server.map(String.init).joined(separator:".")),
      prior == nil || rebind || server == prior?.server else { return nil }
    if expecting == 5 && options[53] == [6] {throw Problem("DHCP request rejected.")}
    guard options[53] == [expecting], let time = options[51], time.count == 4 else { return nil }
    let seconds = time.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    let address = Array(bytes[base+16..<base+20])
    guard seconds > 0, prior == nil || prior?.ip == address else { return nil }
    return Lease(ip:address,server:server,nextHop:Array(bytes[6..<12]),seconds:seconds)
  }
}

final class LeaseClient {
  let handle: OpaquePointer
  init(_ name: String) throws {
    var err = [CChar](repeating:0,count:Int(PCAP_ERRBUF_SIZE))
    guard Adapter.safeName(name), let handle = pcap_open_live(name,2048,0,100,&err) else { throw Problem("DHCP is unavailable.") }
    self.handle = handle
    var filter = bpf_program()
    guard pcap_datalink(handle) == DLT_EN10MB,
      pcap_compile(handle,&filter,"udp src port 67 and dst port 68",1,UInt32.max) == 0 else { throw Problem("DHCP is unavailable.") }
    defer { pcap_freecode(&filter) }
    guard pcap_setfilter(handle,&filter) == 0, pcap_setnonblock(handle,1,&err) == 0 else { throw Problem("DHCP is unavailable.") }
  }
  deinit { pcap_close(handle) }

  func send(_ frame:[UInt8]) throws {
    guard frame.withUnsafeBytes({pcap_inject(handle,$0.baseAddress,$0.count)}) == frame.count else { throw Problem("DHCP is unavailable.") }
  }

  func exchange(_ request:DHCP, prior: DHCP.Lease? = nil, renewing:Bool = false, rebind:Bool = false) throws -> DHCP.Lease {
    let packet = request.frame(prior == nil ? 1 : 3,lease:prior,renewing:renewing,rebind:rebind)
    for delay in [2.0,4.0] {
      try send(packet)
      let until = Date().addingTimeInterval(delay)
      while Date() < until {
        var header:UnsafeMutablePointer<pcap_pkthdr>?
        var ptr:UnsafePointer<UInt8>?
        let status = pcap_next_ex(handle,&header,&ptr)
        if status < 0 { throw Problem("DHCP is unavailable.") }
        if status == 1,let header,let ptr {
          let bytes = Array(UnsafeBufferPointer(start:ptr,count:Int(header.pointee.caplen)))
          if let lease = try request.parse(bytes,expecting:prior == nil ? 2 : 5,prior:prior,rebind:rebind) {return lease}
        } else { usleep(50000) }
      }
    }
    throw Problem("No response from the DHCP server.")
  }
}

extension LeaseClient {
  static func folder(_ id:String) -> String { "/var/run/vna-\(id)" }

  static func launch(_ id:String, host:String, mac:String, uplink:String) throws -> String {
    guard UUID(uuidString:id) != nil, let path = Bundle.main.executableURL?.path,
      Device.validHost(host), Device.normalizedMAC(mac) == mac, Port.allowed(uplink) else { throw Problem("Invalid device settings.") }
    let executable = path.replacingOccurrences(of:"'",with:"'\\''")
    return """
      ifconfig "$n" up
      dir=\(folder(id))
      mkdir -m 700 "$dir"
      '\(executable)' --lease "$n" "$p" "$b" \(uplink) \(host) \(mac) \(id) </dev/null >/dev/null 2>&1 &
      worker=$!
      count=0
      while [ ! -s "$dir/result" ] && kill -0 "$worker" 2>/dev/null && [ "$count" -lt 220 ]; do
        sleep 0.1
        count=$((count+1))
      done
      if [ ! -s "$dir/result" ] || [ -f "$dir/failed" ]; then
        cat "$dir/result" >&2 2>/dev/null || echo 'DHCP is unavailable.' >&2
        kill "$worker" 2>/dev/null || true
        rm -f "$dir/result" "$dir/failed"
        rmdir "$dir" || true
        exit 1
      fi
      ip=$(cat "$dir/result")
      """
  }

  static func serve(_ args:[String]) throws {
    _ = try acquire(args)
  }

  static func acquire(_ args:[String]) throws -> String {
    guard args.count == 9, geteuid() == 0, Adapter.safeName(args[2]), UUID(uuidString:args[8]) != nil else {throw Problem("Invalid device settings.")}
    signal(SIGHUP,SIG_IGN)
    let dir = folder(args[8])
    let result = dir+"/result"
    let name = args[2]
    let d = Device(host:args[6],uplink:args[5],bridge:args[4],peer:args[3],mac:args[7],leaseID:args[8])
    let index = if_nametoindex(name)
    guard d.valid, index != 0, !d.missing else {throw Problem("Invalid device settings.")}
    let files = FileManager.default
    do {
      let port = try Port.available().first { $0.name == d.uplink }
      guard let port,port.dedicated else {throw Problem("Ethernet is unavailable.")}
      let boot = try Adapter.session()
      let client = try LeaseClient(name)
      let request = try DHCP(host:d.host,mac:d.mac)
      let offer = try client.exchange(request)
      guard port.accepts(offer.address),try !Adapter.addresses().contains(offer.address) else {throw Problem("Invalid DHCP address.")}
      let routing = try LANRouting.resolve(port,offer.address)
      let initial = try client.exchange(request,prior:offer)
      guard initial.address == offer.address else { throw Problem("Invalid DHCP address.") }
      let a = Adapter(name:name,ip:initial.address,index:index,boot:boot,device:d,storage:args[8])
      guard try d.matches(a),try !Adapter.addresses().contains(a.ip) else {throw Problem("Invalid DHCP address.")}
      _ = try Adapter.run("/bin/sh",["-c","""
        set -e
        export PATH=/sbin:/usr/sbin:/bin:/usr/bin
        n=\(name)
        ifconfig "$n" inet \(a.ip) netmask 255.255.255.255 up
        ifconfig "$n" | grep -Fq 'inet \(a.ip) netmask 0xffffffff'
        \(routing.setup)
        """])
      try a.ip.write(toFile:result,atomically:true,encoding:.utf8)
      let maintain: @Sendable () -> Void = {
        let files = FileManager.default
        var lease = initial
        var start = Date()
        var next = start.addingTimeInterval(Double(lease.seconds)/2)
        while if_nametoindex(name) == index {
          if files.fileExists(atPath:dir+"/stop") {
            try? client.send(request.frame(7,lease:lease,renewing:true))
            break
          }
          if Date() >= start.addingTimeInterval(Double(lease.seconds)) {
            if (try? d.matches(a)) == true, (try? Adapter.addresses(on:name)) == [a.ip] {
              _ = try? Adapter.run("/bin/sh",["-c",d.removalScript(a)])
            }
            break
          }
          if Date() >= next {
            let rebind = Date() >= start.addingTimeInterval(Double(lease.seconds)*0.875)
            do {
              let renew = try DHCP(host:d.host,mac:d.mac)
              lease = try client.exchange(renew,prior:lease,renewing:true,rebind:rebind)
              start = Date()
              next = start.addingTimeInterval(Double(lease.seconds)/2)
            } catch {
              if error.localizedDescription == "DHCP request rejected." {start = .distantPast; continue}
              next = Date().addingTimeInterval(min(60,max(1,start.addingTimeInterval(Double(lease.seconds)).timeIntervalSinceNow/2)))
            }
          }
          sleep(1)
        }
        for path in [result,dir+"/stop"] { try? files.removeItem(atPath:path) }
        rmdir(dir)
      }
      #if NETWORK_HELPER
      DispatchQueue.global(qos: .utility).async(execute: maintain)
      #else
      maintain()
      #endif
      return a.ip
    } catch {
      files.createFile(atPath:dir+"/failed",contents:nil)
      try? error.localizedDescription.write(toFile:result,atomically:true,encoding:.utf8)
      throw error
    }
  }
}
