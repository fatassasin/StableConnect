import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var shareChannel: FlutterMethodChannel?
  private var audioChannel: FlutterMethodChannel?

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

    let audio = FlutterMethodChannel(name: "stableconnect/audio", binaryMessenger: registrar.messenger())
    audio.setMethodCallHandler { call, result in
      let on = call.arguments as? Bool ?? false
      switch call.method {
      case "allowVoiceProcessing":
        // 会重启声音模块，不能占着主线程（插件自己的声音接口也是这样调的）
        DispatchQueue.global(qos: .userInitiated).async {
          let ok = VoiceProcessing.allow(on)
          DispatchQueue.main.async { result(ok) }
        }
      case "keepAlive":
        result(SilentPlayer.shared.set(on))
      case "silentPlaying":
        result(SilentPlayer.shared.isPlaying)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    audioChannel = audio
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

/// 循环放一段没有声音的声音：App 在后台不录音时，有声音在"播"才不会被系统挂起
final class SilentPlayer {
  static let shared = SilentPlayer()

  private var player: AVAudioPlayer?
  private var wanted = false
  private var watch: Timer?

  var isPlaying: Bool { player?.isPlaying ?? false }

  private init() {
    let center = NotificationCenter.default
    // 被电话、别的 App 打断后系统不会自己接着放
    center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
      let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      if type == AVAudioSession.InterruptionType.ended.rawValue { self?.resume() }
    }
    center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      self?.resume()
    }
  }

  func set(_ on: Bool) -> Bool {
    wanted = on
    guard on else {
      watch?.invalidate()
      watch = nil
      player?.stop()
      player = nil
      return true
    }
    if player == nil {
      player = try? AVAudioPlayer(data: SilentPlayer.silence)
      player?.numberOfLoops = -1
    }
    // WebRTC 声音模块重启时会把声音通道整个关一下，这段声音跟着停，而且系统不发"打断结束"的通知：隔 2 秒看一次
    if watch == nil {
      watch = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.resume() }
    }
    return player?.play() ?? false
  }

  private func resume() {
    if wanted, let player = player, !player.isPlaying { player.play() }
  }

  /// 1 秒的 WAV：8000 Hz、单声道、16 位，全是 0
  private static let silence: Data = {
    let rate: UInt32 = 8000
    let bytes = rate * 2
    var data = Data()
    func add<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    data.append(contentsOf: Array("RIFF".utf8))
    add(36 + bytes)
    data.append(contentsOf: Array("WAVEfmt ".utf8))
    add(UInt32(16))
    add(UInt16(1))
    add(UInt16(1))
    add(rate)
    add(bytes)
    add(UInt16(2))
    add(UInt16(16))
    data.append(contentsOf: Array("data".utf8))
    add(bytes)
    data.append(Data(count: Int(bytes)))
    return data
  }()
}

/// 开关系统的"通话"声音处理。flutter_webrtc 没有提供改的接口，只能找到它建的声音模块直接改；
/// 每一步都先看有没有，插件以后改了名字就返回 false（App 退回通话模式）
enum VoiceProcessing {
  static func allow(_ on: Bool) -> Bool {
    guard let type = NSClassFromString("FlutterWebRTCPlugin"),
          let plugin = object(type as AnyObject, "sharedSingleton"),
          let factory = object(plugin, "peerConnectionFactory"),
          let module = object(factory, "audioDeviceModule") as? NSObject else { return false }
    let set = NSSelectorFromString("setPlatformVoiceProcessingAllowed:")
    guard module.responds(to: set), let imp = module.method(for: set) else { return false }
    typealias Setter = @convention(c) (AnyObject, Selector, ObjCBool) -> Int
    return unsafeBitCast(imp, to: Setter.self)(module, set, ObjCBool(on)) == 0
  }

  private static func object(_ target: AnyObject, _ name: String) -> AnyObject? {
    let get = NSSelectorFromString(name)
    guard target.responds(to: get) else { return nil }
    return target.perform(get)?.takeUnretainedValue()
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
