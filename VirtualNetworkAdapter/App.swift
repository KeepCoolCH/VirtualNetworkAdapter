import Combine
import Network
import SwiftUI
import ServiceManagement
import dnssd

@main
struct EntryPoint {
  @MainActor static func main() {
    if CommandLine.arguments.dropFirst().first == "--lease" {
      do { try LeaseClient.serve(CommandLine.arguments) } catch { exit(1) }
      return
    }
    NetworkApp.main()
  }
}

struct NetworkApp: App {
  @NSApplicationDelegateAdaptor(Runtime.self) private var runtime
  @AppStorage("language") private var language = "system"
  var locale: Locale {
    Locale(
      identifier: language == "system" ? Bundle.main.preferredLocalizations.first ?? "en" : language
    )
  }
  private var languageBundle: Bundle {
    Bundle.main.path(forResource: locale.identifier, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
  }

  var body: some Scene {
    Window("Virtual Network Adapter", id: "main") {
      Workspace(language: $language, runtime: runtime).environment(\.locale, locale)
        .toggleStyle(.switch)
    }
    .windowResizability(.contentSize)
    .windowStyle(.hiddenTitleBar)
    .commands {
      CommandGroup(after: .appInfo) {
        UpdateButton(updates: runtime.updates).environment(\.locale, locale)
      }
      CommandMenu(String(localized: "Language", bundle: languageBundle)) {
        LanguagePicker(selection: $language)
          .environment(\.locale, locale)
      }
    }
    MenuBarExtra {
      AdapterMenu(model: runtime)
        .environment(\.locale, locale)
    } label: {
      AdapterStatusIcon(runtime: runtime)
    }
    Settings {
      PortSettings(runtime: runtime).environment(\.locale, locale)
        .toggleStyle(.switch)
    }
  }
}

struct AdapterStatusIcon: View {
  @ObservedObject var runtime: Runtime

  var body: some View {
    let active = runtime.count > 0
    Image(active ? "AdapterActive" : "AdapterInactive")
      .accessibilityLabel("Virtual Network Adapter")
      .accessibilityValue(active ? Text("Active") : Text("Inactive"))
    if active { Text(verbatim: String(runtime.count)) }
  }
}

struct PortSettings: View {
  @ObservedObject var runtime: Runtime
  @AppStorage("statusPort") private var saved = 54049
  @State private var input = ""
  private var port: Int? {
    guard let value = Int(input), (1024...65535).contains(value) else { return nil }
    return value
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      LoginSettings()
      Divider()
      HelperSettings(runtime: runtime)
      Divider()
      Text("Status page port").font(.headline)
      TextField("54049", text: $input).monospaced()
      Text(
        "Choose a port from 1024 to 65535. If it is in use, macOS automatically selects an available port."
      )
      .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("Default") { input = "54049" }
        Spacer()
        Button("Apply") { if let port { saved = port } }
          .keyboardShortcut(.defaultAction).disabled(port == nil || port == saved)
      }
      Divider()
      AppUpdateSettings(updates: runtime.updates)
    }.padding(20).frame(width: 390).onAppear { input = String(saved) }
  }
}

struct LoginSettings: View {
  @State private var status = SMAppService.mainApp.status
  @State private var failure = ""

  private func setLogin(_ enabled: Bool) {
    failure = ""
    do {
      if enabled {
        try SMAppService.mainApp.register()
      } else {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      failure = error.localizedDescription
    }
    status = SMAppService.mainApp.status
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Toggle("Launch app at login", isOn: Binding(
        get: { status == .enabled }, set: setLogin))
        .controlSize(.small)
      if status == .requiresApproval {
        Text("Allow the app to launch in macOS Login Items.")
          .font(.caption).foregroundStyle(.secondary)
      }
      if !failure.isEmpty {
        Text(verbatim: failure).font(.caption).foregroundStyle(.red)
      }
      if status == .requiresApproval || !failure.isEmpty {
        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
      }
    }
    .onAppear { status = SMAppService.mainApp.status }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      status = SMAppService.mainApp.status
      if status == .enabled { failure = "" }
    }
  }
}

struct LanguagePicker: View {
  @Binding var selection: String

  var body: some View {
    Picker("Language", selection: $selection) {
      Text("System language").tag("system")
      Text("German").tag("de")
      Text("English").tag("en")
    }
    .pickerStyle(.inline)
    .labelsHidden()
  }
}

struct DeviceButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.controlActiveState) private var activeState

  func makeBody(configuration: Configuration) -> some View {
    let highlighted = activeState != .inactive && enabled
    let background = highlighted ? Color.accentColor : Color(nsColor: .quaternaryLabelColor)
    return configuration.label
      .font(.body)
      .padding(.horizontal, 14)
      .frame(height: 24)
      .foregroundStyle(highlighted ? Color.white : Color.primary)
      .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      .contentShape(Rectangle())
      .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.72 : 1)
  }
}

struct Panel: View {
  @Binding var language: String
  @Environment(\.locale) private var locale
  @ObservedObject var model: Profile
  @ObservedObject var discovery: Discovery
  let serviceStatus: SMAppService.Status

  private func languageOption(_ key: String, value: String) -> some View {
    Button {
      language = value
    } label: {
      Text(verbatim: (language == value ? "✓  " : "    ") + translated(key))
    }
  }

  func translated(_ key: String, _ argument: String = "") -> String {
    guard !key.isEmpty, !key.hasPrefix("http://"),
      let path = Bundle.main.path(forResource: locale.identifier, ofType: "lproj"),
      let strings = Bundle(path: path)
    else { return key }
    return strings.localizedString(forKey: key, value: key, table: nil)
      .replacingOccurrences(of: "%@", with: argument)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack(spacing: 14) {
        Image(nsImage: NSApplication.shared.applicationIconImage)
          .resizable()
          .scaledToFit()
          .frame(width: 58, height: 58)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          Text(verbatim: "Virtual Network Adapter").font(.title2.bold()).lineLimit(1)
            .minimumScaleFactor(0.85)
          HStack {
            Circle().fill(model.statusColor).frame(width: 8, height: 8)
            Text(
              model.unknown
                ? translated("Unknown status")
                : model.disconnected
                  ? translated("LAN disconnected")
                  : model.adapter.map { translated("Active") + " · " + $0.name }
                    ?? translated("Inactive")
            )
            .foregroundStyle(.secondary)
          }
        }
        Spacer()
        Menu {
          languageOption("System language", value: "system")
          languageOption("German", value: "de")
          languageOption("English", value: "en")
        } label: {
          Image(systemName: "translate")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Language")
        .accessibilityLabel("Language")
        SettingsLink {
          Image(systemName: "gearshape").imageScale(.large)
        }
        .buttonStyle(.plain)
        .help("Settings…")
        .accessibilityLabel("Settings…")
        if model.busy {
          ProgressView().controlSize(.small)
        }
      }
      if model.adapter == nil {
        if model.choices.isEmpty {
          Text("No active IPv4 interface available.").font(.caption).foregroundStyle(.orange)
        } else {
          Picker("Interface", selection: $model.selected) {
            if model.port == nil { Text(verbatim: model.selected + " · " + translated("Inactive")).tag(model.selected) }
            ForEach(model.choices, id: \.name) { p in
              Text(
                "\(p.name) · \(p.dedicated ? "Ethernet" : p.kind) · \(p.primary)/\(p.mask.nonzeroBitCount)"
              ).tag(p.name)
            }
          }.disabled(model.busy)
        }
      }
      if model.adapter != nil && model.adapter?.endpoint == nil {
        Text("Remove the previous configuration to create a LAN device.").font(.caption)
      } else {
        if let d = model.adapter?.endpoint {
          VStack(alignment: .leading, spacing: 6) {
            Text(d.host + ".local").font(.headline)
            Text((model.choices.first { $0.name == d.uplink }?.kind ?? "LAN") + " · " + d.uplink)
              .monospaced()
            if let url = discovery.url {
              Text(
                "The status page shows the device name and IP address. Open the link on another device on your network to test connectivity."
              )
              .font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
              Link(destination: url) { Text(verbatim: url.absoluteString) }
                .textSelection(.disabled)
            } else {
              Text(translated(discovery.status) + discovery.errorCode).font(.caption).foregroundStyle(
                Color.accentColor)
            }
            if d.mac != nil && !model.disconnected && !model.unknown {
              Text(translated(model.heartbeat, model.heartbeatValue)).font(.caption)
                .foregroundStyle(.secondary)
            }
          }.textSelection(.enabled)
        } else {
          HStack {
            TextField("Device name", text: $model.host).disabled(model.busy)
            if model.host == model.networkHost { Text(".local") }
          }
          if model.host != model.networkHost {
            Text(verbatim: model.networkHost + ".local").font(.caption).foregroundStyle(.secondary)
          }
          if !Device.validHost(model.networkHost) {
            Text("Use 1 to 63 letters (A–Z) or digits (0–9). Hyphens are allowed between characters.")
              .font(.caption).foregroundStyle(.orange)
          }
        }
        if model.shared {
          Label(
            "This interface uses its existing MAC address. A dedicated MAC and separate routing are unavailable.",
            systemImage: "info.circle"
          )
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if model.adapter != nil || model.port != nil {
          VStack(alignment: .leading, spacing: 6) {
            Text("MAC address").font(.headline)
            if let device = model.adapter?.device {
              HStack {
                Text(device.mac).monospaced().textSelection(.enabled)
                Image(systemName: "lock").foregroundStyle(.secondary)
              }.help("Remove the device first to change its MAC address.")
            } else {
              HStack {
                TextField("02:12:34:56:78:9a", text: $model.mac).monospaced()
                Button {
                  model.mac = Device.randomMAC()
                } label: {
                  Image(systemName: "shuffle")
                }.help("Generate a random MAC address")
              }.disabled(model.busy || model.unknown)
              if model.normalizedMAC == nil {
                Text("Use a locally administered unicast address such as 02:12:34:56:78:9a.").font(.caption).foregroundStyle(
                  .orange)
              }
            }
          }
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        if model.adapter == nil && model.port?.dedicated == true {
          Picker("IPv4", selection: $model.automatic) {
            Text("DHCP").tag(true)
            Text("Manual").tag(false)
          }.pickerStyle(.segmented).disabled(model.busy)
            .padding(.bottom, 8)
        }
        if model.usesDHCP && model.adapter == nil {
          Text(
            "The router assigns the IP. The app sends the device name via DHCP. Your router decides whether to display it."
          )
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
          HStack {
            Text("IPv4 address").font(.headline)
            if model.usesDHCP { Text("DHCP").foregroundStyle(.secondary) }
          }
          HStack {
            TextField(model.port?.ipPlaceholder ?? translated("IPv4 address"), text: $model.ip)
              .monospaced()
              .disabled(model.adapter != nil || model.busy || model.unknown)
            Text("/32").foregroundStyle(.secondary)
          }
          if !model.ip.isEmpty && !Adapter.valid(model.ip) {
            Text("Enter a valid unicast IPv4 address without a prefix.").font(.caption).foregroundStyle(.orange)
          }
        }
      }
      if model.shared {
        Text(
          "Use an available IP in the selected network. Bonjour and the status page run while the app is open. Virtual networks may only be accessible to virtual machines."
        )
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else if model.usesDHCP {
        Text(
          "DHCP requires a dedicated MAC address. The IP may change. For a fixed IP, set up a reservation on your router."
        )
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else {
        Text(
          "Choose an unused IP. Creating the Ethernet bridge may briefly interrupt your connection. The bridge is removed with the last device on this interface."
        )
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Toggle("Activate automatically when the app starts", isOn: $model.activateOnLaunch)
        .controlSize(.small)
        .disabled(!model.activateOnLaunch && (model.unknown || (model.adapter == nil && !model.canCreate)))
      if !model.message.isEmpty {
        Text(translated(model.message, model.adapter?.name ?? "")).font(.caption).foregroundStyle(.red)
          .textSelection(.enabled)
          .fixedSize(
            horizontal: false, vertical: true)
      }
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          ServiceBadge(status: serviceStatus)
          if serviceStatus == .enabled && (!model.owner.trustedBuild || (model.adapter != nil && model.adapter?.managed != true)) {
            Label("Admin access required", systemImage: "lock").foregroundStyle(.secondary)
          }
        }.font(.caption)
        Spacer()
        if model.disconnected {
          Button("Repair LAN", action: model.change).buttonStyle(.borderedProminent)
        } else if model.adapter != nil {
          Button("Remove device", role: .destructive, action: model.change)
            .buttonStyle(DeviceButtonStyle())
        } else {
          Button("Create device", action: model.change)
            .buttonStyle(DeviceButtonStyle())
            .disabled(!model.canCreate)
        }
      }
      .controlSize(.regular).disabled(model.busy || model.unknown)
    }
    .padding(.horizontal, 28).padding(.top, 12).padding(.bottom, 14).frame(width: 460)

  }
}

private struct ProfileRow: View {
  @ObservedObject var profile: Profile

  var body: some View {
    HStack {
      Circle().fill(profile.statusColor).frame(width: 8, height: 8)
      VStack(alignment: .leading, spacing: 3) {
        Text(verbatim: profile.title).lineLimit(1)
        Text(verbatim: profile.adapter?.ip ?? profile.selected)
          .monospacedDigit().font(.caption).foregroundStyle(.secondary)
      }
    }.padding(.vertical, 4)
  }
}

struct Workspace: View {
  @Binding var language: String
  @Environment(\.openSettings) private var openSettings
  private static let footer: (version: String?, copyright: String, website: (label: String, url: URL)?) = {
    let bundle = Bundle.main
    let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    let copyright = bundle.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String
    var parts = copyright?.components(separatedBy: .newlines).filter { !$0.isEmpty } ?? []
    var website: (label: String, url: URL)?
    if let address = parts.last, address.hasPrefix("www."),
      let url = URL(string: "https://" + address), url.host == address {
      website = (address, address == "www.kevintobler.ch" ? URL(string: "https://kevintobler.ch")! : url)
      parts.removeLast()
    }
    return (version, parts.joined(separator: " · "), website)
  }()


  @ObservedObject var runtime: Runtime
  @Environment(\.scenePhase) private var phase
  @Environment(\.colorScheme) private var colorScheme
  @State private var deleting = false

  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 16) {
          Text("Adapters").font(.headline)
          Spacer()
          Button(action: runtime.add) { Image(systemName: "plus") }.help("Add adapter")
          Button { deleting = true } label: { Image(systemName: "minus") }
            .help("Delete inactive profile").disabled(!runtime.canDelete)
        }.buttonStyle(.borderless).padding(.horizontal, 14)
        List(selection: Binding<String?>(get: { runtime.selection }, set: {
          if let id = $0 { runtime.selection = id }
        })) {
          ForEach(runtime.profiles) { profile in
            ProfileRow(profile: profile).listRowSeparator(.hidden).tag(profile.id)
          }
        }.listStyle(.sidebar).scrollContentBackground(.hidden)
        VStack(alignment: .leading, spacing: 3) {
          if let version = Self.footer.version {
            HStack(spacing: 4) {
              Text(verbatim: "Version " + version).textSelection(.enabled)
              FooterUpdateButton(updates: runtime.updates)
            }
          }
          Text(verbatim: Self.footer.copyright).textSelection(.enabled)
          if let website = Self.footer.website {
            Link(destination: website.url) { Text(verbatim: website.label) }
              .foregroundStyle(Color.accentColor)
          }
        }
        .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14)
      }
      .padding(.top, 18).padding(.bottom, 14).frame(width: 214)
      .background(Color(white: colorScheme == .dark ? 0.14 : 0.94).ignoresSafeArea())
      if let profile = runtime.current {
        ScrollView {
          Panel(language: $language, model: profile, discovery: profile.discovery, serviceStatus: runtime.serviceStatus).id(profile.id)
        }.frame(width: 468)
      } else {
        Button("Add adapter", action: runtime.add).frame(width: 468)
      }
    }
    .frame(height: min(610, (NSScreen.main?.visibleFrame.height ?? 740) - 65))
    .disabled(runtime.busy)
    .alert("Delete profile?", isPresented: $deleting) {
      Button("Cancel", role: .cancel) {}
      Button("Delete", role: .destructive, action: runtime.delete)
    }
    .task {
      await Task.yield()
      if runtime.shouldOpenSettingsAtLaunch() { openSettings() }
    }
    .onChange(of: phase) { _, newPhase in if newPhase == .active { runtime.refresh() } }
  }
}

struct AdapterMenu: View {
  @ObservedObject var model: Runtime
  @Environment(\.openWindow) private var openWindow
  @AppStorage("language") private var language = "system"

  var body: some View {
    Text(verbatim: "Virtual Network Adapter · \(model.count)")
    ForEach(model.profiles) { profile in
      Button {
        model.selection = profile.id
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
      } label: {
        Text(verbatim: profile.title + (profile.adapter.map { " · " + $0.ip } ?? ""))
      }
    }
    Divider()
    Button("Open window") {
      NSApp.setActivationPolicy(.regular)
      openWindow(id: "main")
      NSApp.activate(ignoringOtherApps: true)
    }
    if let url = model.current?.discovery.url {
      Button("Open status page") { NSWorkspace.shared.open(url) }
    }
    Menu {
      LanguagePicker(selection: $language)
    } label: {
      Label {
        Text("Language")
      } icon: {
        Image(systemName: "translate")
      }
    }
    Divider()
    SettingsLink { Text("Settings…") }
    UpdateButton(updates: model.updates)
    Divider()
    Button("Quit") { NSApp.terminate(nil) }
      .keyboardShortcut("q").disabled(model.busy)
  }
}

@MainActor
final class Runtime: NSObject, NSApplicationDelegate, ObservableObject {
  let updates = AppUpdateController()
  let trustedBuild = HelperClient.trustedBuild
  @Published private(set) var serviceStatus = SMAppService.Status.notRegistered

  private var checkedStartupService = false

  func shouldOpenSettingsAtLaunch() -> Bool {
    guard !checkedStartupService else { return false }
    checkedStartupService = true
    refreshService()
    return serviceStatus != .enabled
  }

  func refreshService() {
    serviceStatus = HelperClient.service.status
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    refreshService()
  }

  private let monitor = NWPathMonitor()
  private var timer: Timer?
  @Published var profiles = [Profile]()
  @Published var selection = ""
  var current: Profile? { profiles.first { $0.id == selection } }
  var count: Int { profiles.filter(\.active).count }
  var busy: Bool { profiles.contains { $0.busy } }
  var canDelete: Bool { current.map { !$0.unknown && $0.adapter == nil && !busy } ?? false }

  override init() {
    super.init()
    let ids = UserDefaults.standard.stringArray(forKey: "profiles") ?? ["adapter"]
    for id in ids where id == "adapter" || UUID(uuidString: id) != nil {
      guard !profiles.contains(where: { $0.id == id }) else { continue }
      profiles.append(Profile(id, owner: self))
    }
    selection = profiles.first?.id ?? ""
  }

  func add() {
    guard !busy else { return }
    let profile = Profile(UUID().uuidString, owner: self)
    profiles.append(profile)
    selection = profile.id
    UserDefaults.standard.set(profiles.map(\.id), forKey: "profiles")
    profile.refresh()
  }

  func delete() {
    guard canDelete, let current else { return }
    current.stop()
    profiles.removeAll { $0.id == current.id }
    selection = profiles.first?.id ?? ""
    UserDefaults.standard.set(profiles.map(\.id), forKey: "profiles")
    UserDefaults.standard.removeObject(forKey: current.id)
    UserDefaults.standard.removeObject(forKey: "settings." + current.id)
  }

  func refresh() {
    guard !busy else { return }
    let ports = try? Port.available()
    for profile in profiles { profile.refresh(ports) }
    processPending()
  }

  func processPending() {
    guard !busy else { return }
    for profile in profiles where profile.shouldRepair() {
      for other in profiles where other.adapter?.device?.bridge == profile.adapter?.device?.bridge {
        other.markRepair()
      }
      profile.change()
      return
    }
    for profile in profiles where profile.consumeLaunchRequest() {
      profile.change()
      if busy { return }
    }
  }

  private func tick() {
    guard !busy else { return }
    profiles.forEach { $0.checkStatus() }
    processPending()
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    refreshService()
    updates.start()
    profiles.forEach { $0.prepareLaunch() }
    refresh()
    monitor.pathUpdateHandler = { [weak self] _ in
      DispatchQueue.main.async { [weak self] in
        guard let self, !self.busy else { return }
        self.refresh()
      }
    }
    monitor.start(queue: .global(qos: .utility))
    let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.tick() }
    }
    self.timer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    sender.setActivationPolicy(.accessory)
    return false
  }

  func applicationWillTerminate(_ notification: Notification) {
    timer?.invalidate()
    monitor.cancel()
    profiles.forEach { $0.stop() }
  }

}

struct ProfileSettings: Codable {
  var host: String
  var mac: String
  var selected: String
  var automatic: Bool
  var manualIP: String
  var activateOnLaunch: Bool?
}

@MainActor
final class Profile: ObservableObject, Identifiable {
  let id: String
  unowned let owner: Runtime
  private var subscriptions = Set<AnyCancellable>()
  private var manualIP = ""
  private var pendingLaunch = false
  @Published var activateOnLaunch = false {
    didSet {
      if !activateOnLaunch { pendingLaunch = false }
      save()
    }
  }

  var canCreate: Bool {
    port != nil && Device.validHost(networkHost) && (shared || normalizedMAC != nil)
      && (usesDHCP || port?.accepts(ip) == true)
  }

  func prepareLaunch() {
    pendingLaunch = activateOnLaunch && !selected.isEmpty
  }

  func consumeLaunchRequest() -> Bool {
    guard pendingLaunch else { return false }
    if adapter != nil || unknown {
      pendingLaunch = false
      return false
    }
    guard port != nil else { return false }
    pendingLaunch = false
    return canCreate
  }

  @Published var heartbeatValue = ""
  @Published var adapter: Adapter?
  @Published var host: String { didSet { save() } }
  var title: String { host.isEmpty ? "Adapter" : host }
  var networkHost: String { host.replacingOccurrences(of: " ", with: "-") }

  private static func defaultName(in owner: Runtime) -> String {
    var number = owner.profiles.count + 1
    let used = Set(owner.profiles.map { $0.networkHost.lowercased() })
    while used.contains("virtualnetworkadapter-\(number)") { number += 1 }
    return "VirtualNetworkAdapter \(number)"
  }
  var active: Bool { adapter != nil && !unknown && !disconnected }
  var statusColor: Color { unknown || disconnected ? .orange : active ? .green : .gray }
  init(_ id: String, owner: Runtime) {
    self.id = id
    self.owner = owner
    let defaults = UserDefaults.standard
    let saved = defaults.data(forKey: "settings." + id).flatMap { try? JSONDecoder().decode(ProfileSettings.self, from: $0) }
    let previous = saved?.host ?? (id == "adapter" ? defaults.string(forKey: "hostname") : nil)
    let legacy = id == "adapter" ? ["Testgeraet", "Testgerät"].contains(previous ?? "")
      : previous == "Adapter\(owner.profiles.count + 1)"
    host = legacy && defaults.data(forKey: id) == nil ? Self.defaultName(in: owner)
      : previous ?? Self.defaultName(in: owner)
    mac = saved?.mac ?? (id == "adapter" ? MACPreference(defaults: defaults).load() : Device.randomMAC())
    selected = saved?.selected ?? ""
    automatic = saved?.automatic ?? true
    manualIP = saved?.manualIP ?? ""
    ip = manualIP
    activateOnLaunch = saved?.activateOnLaunch ?? false
    save()
    for publisher in [objectWillChange, discovery.objectWillChange] {
      publisher.sink { [weak owner] _ in owner?.objectWillChange.send() }.store(in: &subscriptions)
    }
  }

  func save() {
    let value = ProfileSettings(host: host, mac: mac, selected: selected, automatic: automatic, manualIP: manualIP, activateOnLaunch: activateOnLaunch)
    if let data = try? JSONEncoder().encode(value) {
      UserDefaults.standard.set(data, forKey: "settings." + id)
    }
  }

  func stop() {
    pingTask?.cancel()
    discovery.stop()
  }

  var statusPort: Int {
    UserDefaults.standard.integer(forKey: "statusPort") == 0
      ? 54049 : UserDefaults.standard.integer(forKey: "statusPort")
  }
  let discovery = Discovery()
  var updates: AppUpdateController { owner.updates }
  @Published var choices = [Port]()
  @Published var selected = "" { didSet { save() } }
  var port: Port? { choices.first { $0.name == selected } }
  var shared: Bool { adapter.map { $0.sharedHost != nil } ?? (port?.dedicated == false) }
  @Published var ip = "" { didSet { if adapter == nil { manualIP = ip; save() } } }
  @Published var automatic = true { didSet { save() } }
  var usesDHCP: Bool {
    adapter.map { $0.device?.leaseID != nil } ?? (port?.dedicated == true && automatic)
  }
  @Published var mac: String { didSet { save() } }
  var normalizedMAC: String? { Device.normalizedMAC(mac) }
  @Published var busy = false
  @Published var message = ""
  private var repairPolicy = RepairPolicy()
  @Published var heartbeat = ""
  @Published var disconnected = false
  @Published var unknown = true

  private var pingTask: Task<Void, Never>?
  private var pingTarget: Adapter.Endpoint?
  private var lastPort = 0

  private func startHeartbeat(_ active: Adapter?) {
    guard pingTarget != active?.endpoint else { return }
    pingTask?.cancel()
    pingTarget = active?.endpoint
    heartbeat = ""
    guard let a = active, let device = a.device else { return }
    heartbeat = "Checking router…"
    pingTask = Task { [weak self] in
      while !Task.isCancelled {
        let result = await Task.detached(priority: .utility) {
          guard let port = try Port.available().first(where: { $0.name == device.uplink }) else {
            throw Problem("Ethernet is unavailable.")
          }
          let routing = try LANRouting.resolve(port, a.ip)
          try routing.ping(a)
          return routing.gateway
        }.result
        guard !Task.isCancelled else { return }
        guard let self else { return }
        switch result {
        case .success(let gateway):
          self.heartbeatValue = gateway
          self.heartbeat = "Keep-alive · %@ responded · every 30 seconds"
        case .failure:
          self.heartbeatValue = a.name
          self.heartbeat = "No router response on %@ · retrying in 30 seconds"
        }
        do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
      }
    }

  }

  func checkStatus() {
    if !busy && !unknown && !disconnected && lastPort != statusPort {
      lastPort = statusPort
      discovery.update(adapter, preferred: lastPort)
    }
    guard !busy, let d = adapter?.device else { return }
    if d.leaseID != nil, let a = adapter, if_nametoindex(a.name) != a.index {
      refresh()
      message = "The DHCP device is no longer active. Please create it again."
      return
    }
    if d.missing != disconnected || (disconnected && !repairPolicy.attempted && !unknown) {
      refresh()
    }
  }

  func refresh(_ ports: [Port]? = nil) {
    message = ""
    do {
      let previous = adapter
      adapter = try Adapter.load(id)
      if let adapter {
        if let endpoint = adapter.endpoint {
          if networkHost != endpoint.host { host = endpoint.host }
          selected = endpoint.uplink
          if let hardware = endpoint.mac {
            mac = hardware
            automatic = adapter.device?.leaseID != nil
          }
          if !usesDHCP { manualIP = adapter.ip; save() }
        }
        ip = adapter.ip
      } else if previous != nil {
        ip = manualIP
      }
      disconnected = adapter?.device?.missing == true
      if disconnected { message = "The Ethernet bridge is missing. The IP is only reachable locally." }
      choices = try ports ?? Port.available()
      if selected.isEmpty { selected = choices.first?.name ?? "" }
      unknown = false
      lastPort = statusPort
      discovery.update(disconnected ? nil : adapter, preferred: lastPort)
      startHeartbeat(disconnected ? nil : adapter)
    } catch {
      startHeartbeat(nil)
      discovery.stop()
      unknown = true
      message = error.localizedDescription
    }
  }

  func markRepair() { repairPolicy.markAttempt() }

  func shouldRepair() -> Bool {
    guard !unknown else { return false }
    return repairPolicy.shouldRepair(missing: disconnected, ready: choices.contains {
      $0.name == adapter?.device?.uplink && $0.accepts(ip)
    })
  }

  func change() {
    guard !owner.busy, !unknown else { return }
    pendingLaunch = false
    let siblings = owner.profiles.filter { $0 !== self }.compactMap(\.adapter)
    if adapter == nil && siblings.contains(where: {
      $0.endpoint?.host.lowercased() == networkHost.lowercased() ||
      (!shared && $0.device?.mac == normalizedMAC) || (!usesDHCP && $0.ip == ip)
    }) {
      message = "An active device already uses this name, MAC or IP address."
      return
    }
    let key = id
    let existing = siblings.first { $0.device != nil && $0.device?.uplink == selected }
    let repair = disconnected
    if repair {
      guard adapter?.device != nil else { return }
      repairPolicy.markAttempt()
    }
    let current = adapter
    let address = ip
    let target = port
    let label = networkHost
    let hardwareAddress = mac
    let requestLease = usesDHCP
    owner.refreshService()
    let useService = owner.serviceStatus == .enabled && owner.trustedBuild
      && (current == nil || current?.managed == true)
    if useService && current == nil && existing != nil && existing?.managed != true {
      message = "Remove and recreate the original device once before sharing its bridge."
      return
    }
    busy = true
    Task { @MainActor in
      let result = await Task.detached {
        if useService {
          let request = NetworkRequest(
            operation: current == nil ? .create : (repair ? .repair : .remove),
            profile: key, index: current?.index ?? 0, interface: target?.name ?? "",
            host: label, mac: Device.normalizedMAC(hardwareAddress) ?? "",
            ip: current?.ip ?? (requestLease ? "" : address), dhcp: requestLease,
            dedicated: target?.dedicated ?? false)
          try HelperClient.perform(request)
        } else if let current {
          if repair {
            try current.device?.repair(current, siblings: siblings)
          } else {
            try current.remove()
          }
        } else {
          guard let target else { throw Problem("No interface selected.") }
          if target.dedicated {
            _ = try Device.create(
              address, label, target, mac: hardwareAddress, automatic: requestLease, key: key, existing: existing)
          } else {
            _ = try Adapter.createShared(address, host: label, port: target, key: key)
          }
        }
      }.result
      busy = false
      owner.refresh()
      if case .failure(let error) = result { message = error.localizedDescription }
    }
  }
}

final class Discovery: ObservableObject {
  @Published var status = ""
  var url: URL? {
    guard let active, let url = URL(string: status), url.scheme == "http",
      url.host?.lowercased() == active.host.lowercased() + ".local", url.port == Int(port)
    else { return nil }
    return url
  }
  @Published var errorCode = ""
  private var listener: NWListener?
  private var connection: DNSServiceRef?
  private var service: DNSServiceRef?
  private var active: Adapter.Endpoint?
  private var port: UInt16 = 0

  func stop(_ text: String = "") {
    if let service { DNSServiceRefDeallocate(service) }
    if let connection { DNSServiceRefDeallocate(connection) }
    connection = nil
    service = nil
    listener?.cancel()
    listener = nil
    active = nil
    errorCode = ""
    status = text
  }

  deinit { stop() }

  private var preferredPort = 54049

  func update(_ a: Adapter?, preferred: Int) {
    guard let a, let d = a.endpoint else {
      stop()
      return
    }
    if active == d && preferredPort == preferred { return }
    stop("Starting Bonjour…")
    active = d
    preferredPort = preferred
    let number = (1024...65535).contains(preferred) ? preferred : 54049
    listen(a, d, on: NWEndpoint.Port(rawValue: UInt16(number))!)
  }

  private func listen(_ a: Adapter, _ d: Adapter.Endpoint, on requested: NWEndpoint.Port) {
    do {
      let params = NWParameters.tcp
      params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(a.ip), port: requested)
      let server = try NWListener(using: params)
      listener = server
      server.stateUpdateHandler = { [weak self, weak server] state in
        guard let self, let server, self.listener === server else { return }
        switch state {
        case .ready:
          guard let port = server.port else {
            self.stop("No HTTP port available.")
            return
          }
          self.port = port.rawValue
          self.register(a, d)
        case .waiting(.posix(.EADDRINUSE)), .failed(.posix(.EADDRINUSE)):
          if requested != .any && self.connection == nil {
            self.listener = nil
            server.cancel()
            self.listen(a, d, on: .any)
          } else {
            self.stop("No HTTP port available.")
          }
        case .failed(let e): self.stop(e.localizedDescription)
        default: break
        }
      }
      server.newConnectionHandler = { client in
        client.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { client.cancel() }
        client.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
          guard let data, data.starts(with: "GET ".utf8) else {
            client.cancel()
            return
          }
          let body = "\(d.host).local\nIPv4 \(a.ip)\n" + (d.mac.map { "MAC \($0)\n" } ?? "")
          let response =
            "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
          client.send(
            content: Data(response.utf8), completion: .contentProcessed { _ in client.cancel() })
        }
      }
      server.start(queue: .main)
    } catch NWError.posix(.EADDRINUSE) where requested != .any {
      listen(a, d, on: .any)
    } catch { stop(error.localizedDescription) }
  }

  func fail(_ code: DNSServiceErrorType) {
    stop(
      code == kDNSServiceErr_NameConflict
        ? "Bonjour name already in use." : "Bonjour error")
    if code != kDNSServiceErr_NameConflict { errorCode = " \(code)" }
  }

  func register(_ a: Adapter, _ d: Adapter.Endpoint) {
    let idx = if_nametoindex(d.uplink)
    guard idx != 0 else {
      stop("Ethernet is unavailable.")
      return
    }
    var error = DNSServiceCreateConnection(&connection)
    guard error == 0 else {
      fail(error)
      return
    }
    error = DNSServiceSetDispatchQueue(connection, .main)
    guard error == 0 else {
      fail(error)
      return
    }
    var addr = inet_addr(a.ip)
    var record: DNSRecordRef?
    error = DNSServiceRegisterRecord(
      connection, &record, UInt32(kDNSServiceFlagsUnique), idx, "\(d.host).local.", 1, 1, 4, &addr,
      120,
      { _, _, _, e, context in
        guard let context else { return }
        let owner = Unmanaged<Discovery>.fromOpaque(context).takeUnretainedValue()
        if e != 0 { owner.fail(e) } else { owner.publish() }
      }, Unmanaged.passUnretained(self).toOpaque())
    if error != 0 { fail(error) }
  }

  func publish() {
    guard let d = active, service == nil else { return }
    let idx = if_nametoindex(d.uplink)
    guard idx != 0 else {
      stop("Ethernet is unavailable.")
      return
    }
    var error = DNSServiceRegister(
      &service, UInt32(kDNSServiceFlagsNoAutoRename), idx, d.host, "_http._tcp", "local.",
      "\(d.host).local.", port.bigEndian, 0, nil,
      { _, _, e, _, _, _, context in
        guard let context else { return }
        let owner = Unmanaged<Discovery>.fromOpaque(context).takeUnretainedValue()
        if e != 0 {
          owner.fail(e)
        } else if let d = owner.active {
          owner.status = "http://\(d.host).local:\(owner.port)/"
        }
      }, Unmanaged.passUnretained(self).toOpaque())
    guard error == 0 else {
      fail(error)
      return
    }
    error = DNSServiceSetDispatchQueue(service, .main)
    if error != 0 { fail(error) }
  }
}
