import UIKit
import UniformTypeIdentifiers

// ═══════════════════════════════════════════════════════════════════════════
// 系统"共享"菜单里的 Reach：在照片、文件等 App 里选好照片 / 视频 / 文件，
// 点共享 → Reach，就直接传到电脑（电脑上默认存到 图片\StableConnect\来自手机）。
//
// 电脑地址和令牌：主 App 每次打开时写进 App Group 共享文件夹的 connection.json，这里读出来用。
// 所以要先打开过一次 Reach App 并连上电脑。
// ═══════════════════════════════════════════════════════════════════════════

final class ShareViewController: UIViewController {
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let progressView = UIProgressView(progressViewStyle: .default)
    private let button = UIButton(type: .system)

    private let session = URLSession(configuration: .default)
    private var currentTask: URLSessionUploadTask?
    private var observation: NSKeyValueObservation?
    private var cancelled = false
    private var finished = false
    private var workDir: URL?

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        Task { @MainActor in
            await self.run()
        }
    }

    // ── 界面 ─────────────────────────────────────────────────────────────

    private func buildUI() {
        view.backgroundColor = .systemGroupedBackground

        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.layer.cornerRadius = 16
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)

        titleLabel.text = "传到电脑"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        statusLabel.text = "正在准备…"
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.textColor = .secondaryLabel
        statusLabel.numberOfLines = 0
        // 炭灰色，和 Reach 里的进度条一样（photos_screen.dart 的 TransferBar）；系统默认是蓝的
        progressView.progressTintColor = Self.gray(light: 0x3A3A3F, dark: 0x6E6F77)
        progressView.trackTintColor = Self.gray(light: 0xD2D2D6, dark: 0x101114)
        progressView.layer.cornerRadius = 3
        progressView.clipsToBounds = true
        button.tintColor = .label
        button.setTitle("取消", for: .normal)
        button.addTarget(self, action: #selector(buttonTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [titleLabel, progressView, statusLabel, button])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.widthAnchor.constraint(equalToConstant: 300),
            progressView.heightAnchor.constraint(equalToConstant: 6),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
        ])
    }

    private static func gray(light: Int, dark: Int) -> UIColor {
        UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                           blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
        }
    }

    private func show(_ text: String, progress: Double? = nil) {
        statusLabel.text = text
        progressView.setProgress(Float(progress ?? 0), animated: false)
    }

    private func fail(_ text: String) {
        finished = true
        titleLabel.text = "没传完"
        show(text)
        button.setTitle("关闭", for: .normal)
    }

    @objc private func buttonTapped() {
        if finished {
            close()
            return
        }
        cancelled = true
        currentTask?.cancel()
        cleanUp()
        extensionContext?.cancelRequest(withError: NSError(
            domain: "StableConnect", code: 1, userInfo: [NSLocalizedDescriptionKey: "已取消"]))
    }

    private func close() {
        cleanUp()
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }

    private func cleanUp() {
        observation = nil
        if let dir = workDir {
            try? FileManager.default.removeItem(at: dir)
            workDir = nil
        }
    }

    // ── 流程 ─────────────────────────────────────────────────────────────

    private func run() async {
        guard let conn = Connection.load() else {
            fail("还没连过电脑：请先打开 Reach App，连上电脑后再来共享。")
            return
        }
        let files: [URL]
        do {
            files = try await collectFiles()
        } catch {
            if !cancelled { fail("读不出要共享的内容：\(error.localizedDescription)") }
            return
        }
        if cancelled { return }
        if files.isEmpty {
            fail("没有能传的照片、视频或文件。")
            return
        }

        let sizes = files.map { url -> Int64 in
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        }
        let total = max(sizes.reduce(0, +), 1)
        var before: Int64 = 0
        var folder = ""
        for (i, file) in files.enumerated() {
            let prefix = files.count > 1 ? "第 \(i + 1) / \(files.count) 个 · " : ""
            do {
                folder = try await upload(file, conn: conn) { [weak self] sent in
                    guard let self = self, !self.cancelled else { return }
                    let done = before + sent
                    self.show("\(prefix)\(Self.size(done)) / \(Self.size(total))\n\(file.lastPathComponent)",
                              progress: Double(done) / Double(total))
                }
            } catch {
                if cancelled { return }
                let sent = i > 0 ? "传了 \(i) 个，剩下的没传：" : ""
                fail(sent + Self.message(for: error))
                return
            }
            before += sizes[i]
        }

        finished = true
        titleLabel.text = "传好了"
        show("已传 \(files.count) 个到电脑" + (folder.isEmpty ? "" : "：\n\(folder)"), progress: 1)
        button.setTitle("完成", for: .normal)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        close()
    }

    /// 把共享进来的东西复制到自己的临时文件夹（系统给的临时文件过一会儿就没了）
    private func collectFiles() async throws -> [URL] {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        workDir = dir

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        var result: [URL] = []
        for (i, provider) in providers.enumerated() {
            if cancelled { break }
            show(providers.count > 1 ? "正在准备 \(i + 1) / \(providers.count)…" : "正在准备…")
            guard let type = Self.bestType(provider) else { continue }
            result.append(try await copyShared(provider, type: type, into: dir, index: i))
        }
        return result
    }

    /// 照片优先，其次视频，再其次任何文件（第一个注册的通常就是原图 / 原视频）
    static func bestType(_ provider: NSItemProvider) -> String? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        for wanted in [UTType.image, UTType.movie, UTType.audiovisualContent, UTType.data] {
            if let t = types.first(where: { $0.conforms(to: wanted) }) { return t.identifier }
        }
        return nil
    }

    private func copyShared(_ provider: NSItemProvider, type: String, into dir: URL, index: Int) async throws -> URL {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<URL, Error>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                guard let url = url else {
                    cont.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                    return
                }
                do {
                    let name = Self.fileName(provider: provider, url: url, type: type, index: index)
                    let stem = (name as NSString).deletingPathExtension
                    let ext = (name as NSString).pathExtension
                    var target = dir.appendingPathComponent(name)
                    var n = 2
                    while FileManager.default.fileExists(atPath: target.path) {
                        target = dir.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
                        n += 1
                    }
                    try FileManager.default.copyItem(at: url, to: target)
                    cont.resume(returning: target)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    /// 文件名：照片 App 给的名字（比如 IMG_1234）+ 原来的扩展名
    static func fileName(provider: NSItemProvider, url: URL, type: String, index: Int) -> String {
        var ext = url.pathExtension
        if ext.isEmpty { ext = UTType(type)?.preferredFilenameExtension ?? "" }
        var stem = provider.suggestedName ?? url.deletingPathExtension().lastPathComponent
        if !ext.isEmpty, (stem as NSString).pathExtension.lowercased() == ext.lowercased() {
            stem = (stem as NSString).deletingPathExtension
        }
        stem = stem.replacingOccurrences(of: "/", with: "_").trimmingCharacters(in: .whitespaces)
        if stem.isEmpty { stem = "共享_\(index + 1)" }
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    // ── 上传（和 App 里"照片传到电脑"用同一个接口）──────────────────────────

    private func upload(_ file: URL, conn: Connection, onSent: @escaping (Int64) -> Void) async throws -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = conn.host
        parts.port = conn.port
        parts.path = "/api/files/inbox"
        parts.percentEncodedQuery = "name=" + (file.lastPathComponent.addingPercentEncoding(withAllowedCharacters: allowed) ?? "file")
        guard let url = parts.url else { throw ShareError("电脑地址不对，请在 Reach App 的设置里检查") }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(conn.token, forHTTPHeaderField: "X-Token")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60 // 60 秒一点数据都没动才算断

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            let task = session.uploadTask(with: request, fromFile: file) { data, response, error in
                if let error = error {
                    cont.resume(throwing: error)
                    return
                }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let json = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
                switch status {
                case 200:
                    cont.resume(returning: json["folder"] as? String ?? "")
                case 401:
                    cont.resume(throwing: ShareError("令牌错误：请打开 Reach App，在设置里重新填写"))
                default:
                    cont.resume(throwing: ShareError(json["error"] as? String ?? "电脑那边出错了（\(status)）"))
                }
            }
            observation = task.observe(\.countOfBytesSent, options: [.new]) { t, _ in
                let sent = t.countOfBytesSent
                DispatchQueue.main.async { onSent(sent) }
            }
            currentTask = task
            task.resume()
        }
    }

    static func message(for error: Error) -> String {
        if let e = error as? ShareError { return e.message }
        if error is URLError { return "连不上电脑：请确认 Tailscale 已连接、电脑上的遥控器正在运行" }
        return error.localizedDescription
    }

    static func size(_ bytes: Int64) -> String {
        let b = Double(bytes)
        if b < 1024 * 1024 { return String(format: "%.0f KB", b / 1024) }
        if b < 1024 * 1024 * 1024 { return String(format: "%.1f MB", b / 1024 / 1024) }
        return String(format: "%.2f GB", b / 1024 / 1024 / 1024)
    }
}

struct ShareError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// 主 App 写下的连接设置
struct Connection: Decodable {
    let host: String
    let port: Int
    let token: String

    static func load() -> Connection? {
        for dir in SharedContainer.candidates() {
            if let data = try? Data(contentsOf: dir.appendingPathComponent("connection.json")),
               let conn = try? JSONDecoder().decode(Connection.self, from: data),
               !conn.host.isEmpty, !conn.token.isEmpty {
                return conn
            }
        }
        return nil
    }
}

/// App 和扩展共用的文件夹（App Group）。
/// AltStore 签名时会把组名改成带团队编号的（写在 Info.plist 的 ALTAppGroups 里），所以几种名字都试一下
enum SharedContainer {
    static let defaultGroup = "group.io.github.fatassasin.stableconnect"

    static func candidates() -> [URL] {
        // 扩展在 App 里面：Runner.app/PlugIns/ShareExtension.appex
        let appBundle = Bundle(url: Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent())
        var ids: [String] = []
        for bundle in [Bundle.main, appBundle].compactMap({ $0 }) {
            ids += (bundle.object(forInfoDictionaryKey: "ALTAppGroups") as? [String]) ?? []
        }
        if let id = appBundle?.bundleIdentifier { ids.append("group." + id) }
        ids.append(defaultGroup)
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
            .compactMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    }
}
