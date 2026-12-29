import Foundation
import ServiceManagement
import SwiftUI

enum HelperClient {
  static let service = SMAppService.daemon(plistName: ServiceIdentity.label + ".plist")

  static var trustedBuild: Bool {
    var code: SecCode?
    var requirement: SecRequirement?
    let rule = ServiceIdentity.requirement("com.VirtualNetworkAdapter")
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
      SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
      let requirement else { return false }
    return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
  }

  static func perform(_ request: NetworkRequest) throws {
    try request.validate()
    let connection = NSXPCConnection(machServiceName: ServiceIdentity.label, options: .privileged)
    connection.remoteObjectInterface = NSXPCInterface(with: NetworkService.self)
    connection.setCodeSigningRequirement(ServiceIdentity.requirement(ServiceIdentity.label))
    connection.resume()
    defer { connection.invalidate() }
    let unavailable = Problem("Network service unavailable.")
    guard let proxy = connection.synchronousRemoteObjectProxyWithErrorHandler({ _ in }) as? NetworkService
    else { throw unavailable }
    var response: Data?
    var failure: String?
    proxy.perform(try JSONEncoder().encode(request)) { data, error in
      response = data
      failure = error
    }
    if let failure { throw Problem(failure) }
    guard let response else { throw unavailable }
    let adapter = try JSONDecoder().decode(Adapter?.self, from: response)
    if request.operation == .remove {
      guard adapter == nil else { throw unavailable }
      UserDefaults.standard.removeObject(forKey: request.profile)
    } else {
      guard let adapter, adapter.key == request.profile, adapter.managed == true else { throw unavailable }
      UserDefaults.standard.set(response, forKey: request.profile)
    }
  }
}

struct ServiceBadge: View {
  let status: SMAppService.Status

  var body: some View {
    switch status {
    case .enabled:
      Label("Network service", systemImage: "checkmark.shield").foregroundStyle(.green)
    case .requiresApproval:
      Label("Approval required", systemImage: "exclamationmark.shield").foregroundStyle(.orange)
    default:
      Label("Network service not installed", systemImage: "xmark.shield").foregroundStyle(.red)
    }
  }
}

struct HelperSettings: View {
  @ObservedObject var runtime: Runtime
  @State private var failure = ""
  @State private var changing = false
  @State private var installing = false
  private var installed: Bool {
    runtime.serviceStatus == .enabled || runtime.serviceStatus == .requiresApproval
  }
  private var inUse: Bool {
    runtime.profiles.contains { $0.adapter?.managed == true || $0.unknown }
  }

  private func change() {
    failure = ""
    installing = !installed
    changing = true
    Task { @MainActor in
      defer {
        runtime.refreshService()
        changing = false
      }
      do {
        if !installing {
          guard !inUse else { return }
          try await HelperClient.service.unregister()
        } else {
          guard HelperClient.trustedBuild else {
            throw Problem("A signed release build is required.")
          }
          try HelperClient.service.register()
        }
      } catch {
        runtime.refreshService()
        if !installing || (runtime.serviceStatus != .enabled && runtime.serviceStatus != .requiresApproval) {
          failure = error.localizedDescription
        }
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Network service").font(.headline)
        Spacer()
        switch runtime.serviceStatus {
        case .enabled: Text("Active").foregroundStyle(.green)
        case .requiresApproval: Text("Approval required").foregroundStyle(.orange)
        default: Text("Not installed").foregroundStyle(.red)
        }
      }
      Text("Approve the service once to manage new adapters without repeated password prompts.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        if installed {
          Button("Uninstall", action: change).disabled(inUse)
        } else {
          Button("Install", action: change)
        }
        if runtime.serviceStatus == .requiresApproval {
          Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
        }
      }.disabled(changing || runtime.busy)
      if installed && inUse {
        Text("Remove devices managed by the service before uninstalling it.")
          .font(.caption).foregroundStyle(.secondary)
      }
      if !failure.isEmpty {
        Text(LocalizedStringKey(failure)).font(.caption).foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
    }
    .onAppear { runtime.refreshService() }
    .onChange(of: runtime.serviceStatus) { _, status in
      if installing ? status == .enabled : status == .notRegistered {
        failure = ""
      }
    }
  }
}
