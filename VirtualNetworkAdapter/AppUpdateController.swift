import SwiftUI

@MainActor
final class AppUpdateController: ObservableObject {
  private let defaults = UserDefaults.standard
  private var timer: Timer?
  private var manual = false
  @Published private(set) var checking = false
  @Published private(set) var available: AppUpdate?
  @Published private(set) var status: String?
  @Published private(set) var lastChecked =
    UserDefaults.standard.object(forKey: "AppUpdateLastChecked") as? Date
  @Published var automatic = UserDefaults.standard.bool(forKey: "AppUpdateAutomaticChecks") {
    didSet {
      defaults.set(automatic, forKey: "AppUpdateAutomaticChecks")
      if automatic { checkIfDue() }
    }
  }

  func start() {
    guard timer == nil else { return }
    timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.checkIfDue() }
    }
    checkIfDue()
  }

  private func checkIfDue() {
    let last = defaults.object(forKey: "AppUpdateLastAttempt") as? Date ?? .distantPast
    if automatic && (last > Date() || Date().timeIntervalSince(last) >= 86400) {
      check(manual: false)
    }
  }

  func check(manual: Bool = true) {
    self.manual = self.manual || manual
    guard !checking else { return }
    checking = true
    status = nil
    available = nil
    defaults.set(Date(), forKey: "AppUpdateLastAttempt")
    Task {
      defer {
        checking = false
        self.manual = false
      }
      do {
        let update = try await AppUpdate.fetch()
        guard let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
          let number = Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
          let build = Int(number)
        else { throw URLError(.cannotParseResponse) }
        lastChecked = Date()
        defaults.set(lastChecked, forKey: "AppUpdateLastChecked")
        if update.isNewer(than: version, build: build) {
          available = update
          status = "A new version is available."
          let id = "\(update.version):\(update.build)"
          if self.manual || (automatic && defaults.string(forKey: "AppUpdateLastNotified") != id) {
            defaults.set(id, forKey: "AppUpdateLastNotified")
            present()
          }
        } else {
          status = "You're up to date."
          if self.manual { present() }
        }
      } catch {
        status =
          (error as? URLError)?.code == .notConnectedToInternet
          ? "No internet connection."
          : "Could not retrieve valid update information. Try again later."
        if self.manual { present() }
      }
    }
  }

  var details: String {
    if let available { return "\(available.version) (Build \(available.build))" }
    guard lastChecked != nil, status == "You're up to date.",
      let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
      let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
    else { return "" }
    return "\(v) (Build \(b))"
  }

  private func present() {
    let preference = defaults.string(forKey: "language") ?? "system"
    let language =
      preference == "system" ? Bundle.main.preferredLocalizations.first ?? "en" : preference
    let bundle =
      Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    func text(_ key: String) -> String {
      bundle.localizedString(forKey: key, value: key, table: nil)
    }
    let alert = NSAlert()
    alert.messageText = text("App Updates")
    alert.informativeText = text(status ?? "")
    if !details.isEmpty { alert.informativeText += "\nVirtual Network Adapter " + details }
    NSApp.activate(ignoringOtherApps: true)
    if let available {
      alert.informativeText +=
        "\n\n"
        + text(
          "The download opens in your browser. Remove the virtual device and quit the app before installing."
        )
      alert.addButton(withTitle: text("Open Download"))
      alert.addButton(withTitle: text("Later"))
      if alert.runModal() == .alertFirstButtonReturn {
        NSWorkspace.shared.open(available.downloadURL)
      }
    } else {
      alert.addButton(withTitle: "OK")
      alert.runModal()
    }
  }
}

struct UpdateButton: View {
  @ObservedObject var updates: AppUpdateController
  var body: some View {
    Button("Check for Updates…") { updates.check() }.disabled(updates.checking)
  }
}

struct FooterUpdateButton: View {
  @ObservedObject var updates: AppUpdateController

  var body: some View {
    Button { updates.check() } label: {
      ZStack {
        if updates.checking {
          ProgressView().controlSize(.mini)
        } else {
          Image(systemName: "arrow.triangle.2.circlepath.circle")
            .font(.system(size: 15))
        }
      }
      .frame(width: 20, height: 20)
      .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .accessibilityLabel("Check for Updates…")
    .help("Check for Updates…")
    .disabled(updates.checking)
  }
}

struct AppUpdateSettings: View {
  @ObservedObject var updates: AppUpdateController
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("App Updates").font(.headline)
      Toggle("Automatically Check for Updates", isOn: $updates.automatic)
        .controlSize(.small)
      Text("Checks daily while the app is running, including in the menu bar. You install updates manually.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        UpdateButton(updates: updates)
        if updates.checking { ProgressView().controlSize(.small) }
        if let update = updates.available {
          Link("Open Download", destination: update.downloadURL)
        }
      }
      if let status = updates.status {
        Text(LocalizedStringKey(status)).font(.caption)
        if !updates.details.isEmpty { Text(verbatim: updates.details).font(.caption) }
      }
      if let date = updates.lastChecked {
        LabeledContent("Last Successful Check") {
          Text(date, format: .dateTime.day().month().year().hour().minute())
        }.font(.caption).foregroundStyle(.secondary)
      }
    }
  }
}
