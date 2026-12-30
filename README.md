![Virtual Network Adapter for macOS](images/VirtualNetworkAdapter-Banner.jpg)

# 🌐 Virtual Network Adapter for macOS

**Virtual Network Adapter** lets you add multiple IPv4 addresses to your Mac on your local network. On supported Ethernet connections, each virtual device has its own MAC address and can request an IP address from your router.

Current project version **1.0.0** | Build **1** | Developed by **Kevin Tobler** 🌐 [www.kevintobler.ch](https://kevintobler.ch)

---

🍎 **Apple Silicon and Intel · macOS 14.6 Sonoma or newer**

[![Download Virtual Network Adapter](https://img.shields.io/badge/Download-VirtualNetworkAdapter-blue)](https://github.com/KeepCoolCH/VirtualNetworkAdapter/releases/tag/1.0.0)

## 🚀 Main features

- Run several adapters on the same Ethernet connection or use different interfaces.
- Use DHCP by default or assign an IPv4 address manually.
- Save profiles and choose which devices activate when the app starts.
- Find the device by its Bonjour name and open its status page from another computer.
- See the active adapter count in the menu bar, even with the window closed.
- Follow the system language or switch between English and German.

## Installation

If a release is available, open its DMG, drag **VirtualNetworkAdapter** to **Applications** and launch it from there.

Settings open automatically at launch if the optional network service is missing or awaiting approval. You can close Settings and use administrator prompts instead. Reopen Settings with the gear icon or **⌘,**.

## 📸 Screenshots

### DHCP setup

![DHCP setup](images/VirtualNetworkAdapter-dhcp-build1.png)

### Manual address

![Manual address](images/VirtualNetworkAdapter-manual-build1.png)

### Active device

![Active device](images/VirtualNetworkAdapter-active-build1.png)

### Settings

![Settings](images/VirtualNetworkAdapter-settings-build1.png)

## Build from source

Open [VirtualNetworkAdapter.xcodeproj](VirtualNetworkAdapter.xcodeproj) in Xcode and select the **VirtualNetworkAdapter** target. The project uses the macOS SDK and system libpcap library. No additional packages are required.

For a local Debug build without the project’s signing team, run these commands from the repository root with Xcode installed.

```sh
xcodebuild -project VirtualNetworkAdapter.xcodeproj -target VirtualNetworkAdapter -configuration Debug CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
open build/Debug/VirtualNetworkAdapter.app
```

The local Debug build uses administrator prompts. The optional network service requires a Developer ID Application signed Release app and matching helper. Keep the app ID `com.VirtualNetworkAdapter` and service ID `com.VirtualNetworkAdapter.NetworkService` fixed across releases. Change only the version and build numbers for updates. Both check the signing team and identifier of their XPC peer. If you maintain a fork, update the signing configuration and the team in `NetworkService.swift` for your own builds.

## Setup

1. Select your network interface. Use wired Ethernet for a dedicated MAC address and DHCP. On Wi-Fi and other interfaces without bridge support, the additional IP address shares the interface’s MAC address and requires manual configuration.
2. Enter a device name such as `StudioServer`. Spaces become hyphens in the network name. For example, `VirtualNetworkAdapter 1` becomes `VirtualNetworkAdapter-1.local`. Use 1–63 letters (A–Z, a–z), digits or hyphens, starting and ending with a letter or digit.
3. Choose **DHCP** or **Manual**. For manual setup, choose an unused address in the same subnet, outside the router’s DHCP pool.
4. Click **Create device** and approve the administrator prompt if requested. Creating the Ethernet bridge may briefly interrupt your connection.

Use **+** in the sidebar to add another profile. Choose a unique name and, on wired Ethernet, a unique MAC address. Click **Create device** for each profile you want to activate. Devices on the same Ethernet interface share a bridge. If an older version created the original device, remove and recreate it once before sharing its bridge.

**Remove device** deactivates the selected adapter and keeps its settings. The last device on an interface also removes the bridge. Use **−** to delete an inactive profile. Each active address has its own status page and can use the same port.

The app remembers each profile’s name, interface, MAC address, IPv4 mode, manual address and startup preference. To change a dedicated MAC address, remove the device, then enter a locally administered unicast address or use the shuffle button. The new address may change the DHCP lease.

DHCP sends the device name to your router. Whether the router displays it depends on its firmware. To keep a predictable IP address, reserve the virtual MAC address in your router’s DHCP settings.

## Menu bar and device status

Select a profile in the menu bar to open its details. You can also open the selected device’s status page, change the language, open Settings or check for updates.

The sidebar dot is green for an active adapter, grey for an inactive one and orange when the bridge is missing or the status is unknown. A green dot indicates local configuration. Test access from another computer to confirm LAN connectivity.

Close the window to keep Bonjour, the status page and keep-alive running in the menu bar. Quitting stops these services but can leave the network interface in place. Remove all active devices before quitting to clear all bridges and routing rules. After a restart, activate saved profiles manually or enable automatic activation.

## Optional network service

1. Move the signed Release app to Applications before registering the service. Open the app from that location.
2. Choose **Settings → Network service → Install**. If approval is required, choose **Open Login Items** and approve the background service in macOS.
3. Once the status is **Active**, create your devices. For devices created before installation, remove and recreate them once to switch to service management.

The shield shows the service status separately from the adapter’s status.

| Shield | Meaning |
| --- | --- |
| Green | macOS has enabled the network service. |
| Orange | Approval is pending in Login Items. |
| Red | The service is not installed or could not be found. |

The service handles creation, removal and bridge repair for the signed app in the current console session. No administrator password is stored. Without the service, the app continues to use macOS administrator prompts.

To uninstall, remove the devices managed by the service, then choose **Settings → Network service → Uninstall** before moving or deleting the app.

## Startup

Enable **Launch app at login** in Settings to open the app when you sign in to macOS. If macOS requests approval, open Login Items from Settings.

Select **Activate automatically when the app starts** on each profile you want to activate. Both options are off by default. The app skips devices that are already active and processes the other profiles one at a time. macOS may ask for administrator approval. Removing a device leaves its startup preference intact.

## Connectivity

On wired Ethernet, the app needs an IPv4 gateway in the same subnet. It checks the gateway every 30 seconds using the virtual address. A router may ignore ping even when the device is reachable. If the bridge disappears, the app attempts to restore it when the interface is ready. Use **Repair LAN** to retry.

Open the status link on another device on the same LAN. The app tries port `54049` by default and selects an available port if it is busy. To change the preferred port, open **Settings → Status page port**, enter a value from `1024` to `65535` and click **Apply**. Use the actual port shown in the adapter’s link for both tests.

```sh
curl http://StudioServer.local:54049/
curl http://192.168.50.42:54049/
```

The examples use the StudioServer profile shown above. The HTTP status page displays the device name, IPv4 address and dedicated MAC address, if present, without a login. Use it on trusted networks.

| Symptom | What to check |
| --- | --- |
| The interface is missing | Check that it is active and has a primary IPv4 address. |
| A DHCP device becomes inactive | Check the DHCP server and recreate the device if its lease expired. |
| Only the IP address works | Check that the client supports mDNS and that multicast traffic can reach it. |
| Neither address works | Confirm the current IP and port, then check the firewall and client isolation on the router. |
| The status page works but another service does not | Check that the service listens on the virtual IP or all interfaces and that you are using its own port. |

## 🐳 Docker

Once the address is active, publish a container port on that IP with a Docker runtime that supports binding to a specific host address.

```sh
docker run --rm --name studio-web -p 192.168.50.42:8080:80 nginx:alpine
```

Open `http://192.168.50.42:8080/` from another computer. If the DHCP address changes, recreate the container with the new address. This mapping controls incoming connections to the web server. It does not route all container traffic through the adapter.

## 🔄 Updates

Use the button next to the version number to check for updates. Automatic checks are off by default. If enabled, the app checks about once a day while running, including in the menu bar.

The app compares the version and build number in the update feed with the installed copy. If you choose to download an update, the app opens the DMG link in your browser. Install the update manually.

---

## 🧑‍💻 Developer

**Kevin Tobler**  
🌐 [www.kevintobler.ch](https://www.kevintobler.ch)
