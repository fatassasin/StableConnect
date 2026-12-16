import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var shareChannel: FlutterMethodChannel?

  /// "用其他 App 打开"的弹窗：要一直留着引用，不然弹窗会被提前回收
  private var openInController: UIDocumentInteractionController?

  private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // 切到后台时向系统多要一点时间（约 30 秒）：实时画面没开喇叭时也能保持连接一会儿，
    // 很快切回来就不用重连；到时间系统会叫我们结束，按规矩结束掉
    let center = NotificationCenter.default
    center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
      self?.beginBackgroundTime()
    }
    center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
      self?.endBackgroundTime()
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  private func beginBackgroundTime() {
    endBackgroundTime()
    backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "keep-live") { [weak self] in
      self?.endBackgroundTime()
    }
  }

  private func endBackgroundTime() {
    guard backgroundTask != .invalid else { return }
    UIApplication.shared.endBackgroundTask(backgroundTask)
    backgroundTask = .invalid
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // 把电脑地址和令牌交给"共享"菜单里的 StableConnect（共享扩展），它直接传文件到电脑
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "StableConnectShare") else { return }
    let channel = FlutterMethodChannel(name: "stableconnect/share", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "saveConnection":
        guard let args = call.arguments as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: args) else {
          result(false)
          return
        }
        result(SharedContainer.write(data, name: "connection.json"))
      case "openInstaller":
        // 把下载好的安装包交给 SideStore：弹出"用其他 App 打开"，里面只列能打开 .ipa 的 App
        guard let args = call.arguments as? [String: Any],
              let path = args["path"] as? String else {
          result(false)
          return
        }
        let rect = CGRect(x: args["x"] as? Double ?? 0, y: args["y"] as? Double ?? 0,
                          width: args["w"] as? Double ?? 0, height: args["h"] as? Double ?? 0)
        result(self?.openInstaller(URL(fileURLWithPath: path), from: rect) ?? false)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    shareChannel = channel
  }

  private func openInstaller(_ url: URL, from rect: CGRect) -> Bool {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    guard let view = window?.rootViewController?.view else { return false }
    let controller = UIDocumentInteractionController(url: url)
    controller.uti = "com.apple.itunes.ipa"
    openInController = controller
    // 手机上没有能打开 .ipa 的 App 时返回 false，什么也不弹
    let anchor = rect.isEmpty ? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1) : rect
    return controller.presentOpenInMenu(from: anchor, in: view, animated: true)
  }
}

/// App 和共享扩展共用的文件夹（App Group）。
/// AltStore / SideStore 签名时会把组名改成带团队编号的（写在 Info.plist 的 ALTAppGroups 里），所以几种名字都试一下
enum SharedContainer {
  static let defaultGroup = "group.io.github.fatassasin.stableconnect"

  static func candidates() -> [URL] {
    var ids = (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]) ?? []
    if let id = Bundle.main.bundleIdentifier { ids.append("group." + id) }
    ids.append(defaultGroup)
    var seen = Set<String>()
    return ids.filter { seen.insert($0).inserted }
      .compactMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
  }

  /// 写进第一个能写的共享文件夹；都不能写（没有 App Group 权限）返回 false
  static func write(_ data: Data, name: String) -> Bool {
    for dir in candidates() {
      do {
        try data.write(to: dir.appendingPathComponent(name),
                       options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return true
      } catch {
        continue
      }
    }
    return false
  }
}
