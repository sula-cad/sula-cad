import UIKit
import WebKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        return true
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let w = UIWindow(windowScene: windowScene)
        w.rootViewController = MainController()
        w.makeKeyAndVisible()
        window = w
    }
}

/// Экран приложения: интерфейс лежит внутри (index.html), а память,
/// выгрузка, буфер обмена и Bluetooth работают через систему.
final class MainController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
    private var web: WKWebView!
    private let store = Store()
    private let laser = Laser()
    private let voice = Voice()

    override var preferredStatusBarStyle: UIStatusBarStyle { return .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.043, green: 0.333, blue: 0.376, alpha: 1)

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "zamer")
        web = WKWebView(frame: view.bounds, configuration: config)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.navigationDelegate = self
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(web)

        laser.onState = { [weak self] text, ready in
            self?.call("__laser", [text, ready])
        }
        laser.onMeasure = { [weak self] mm, edge, isLength in
            self?.call("__measure", [mm, edge, isLength])
        }
        loadPage()
    }

    private func loadPage() {
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html"),
              let html = try? String(contentsOf: url, encoding: .utf8) else { return }
        web.loadHTMLString(html, baseURL: URL(string: "https://zamer.local/"))
    }

    // Система выгрузила страницу из памяти: открываем заново, данные на диске.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loadPage()
    }

    /// Вызов функции на странице. Аргументы передаются как JSON.
    private func call(_ function: String, _ args: [Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: args),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.\(function)&&window.\(function)(...\(json))", completionHandler: nil)
    }

    private func reply(_ id: Int, _ ok: Bool, _ value: Any) {
        DispatchQueue.main.async { self.call("__reply", [id, ok, value]) }
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard let m = message.body as? [String: Any],
              let id = (m["id"] as? NSNumber)?.intValue,
              let op = m["op"] as? String else { return }
        let folder = m["s"] as? String ?? ""
        let key = m["k"] as? String ?? ""
        let value = m["v"] as? String ?? ""

        switch op {
        case "put":
            store.put(folder, key, value) { self.reply(id, $0, "") }
        case "get":
            store.get("blobs", key) { self.reply(id, $0 != nil, $0 ?? "") }
        case "all":
            store.all(folder) { self.reply(id, true, $0) }
        case "rm":
            store.remove(folder, key) { self.reply(id, true, "") }
        case "copy":
            UIPasteboard.general.string = value
            reply(id, true, "")
        case "share":
            share([(key, value)]) { self.reply(id, $0, "") }
        case "shareMany":
            let list = m["files"] as? [[String: Any]] ?? []
            share(list.map { ($0["n"] as? String ?? "", $0["v"] as? String ?? "") }) { self.reply(id, $0, "") }
        case "rec":
            guard let url = store.path("audio", key) else {
                reply(id, false, "")
                return
            }
            voice.record(to: url) { self.reply(id, $0, "") }
        case "recStop":
            reply(id, voice.stop(), "")
        case "play":
            reply(id, store.path("audio", key).map { voice.play($0) } ?? false, "")
        case "voice":
            store.get("audio", key) { self.reply(id, $0 != nil, $0 ?? "") }
        case "laser":
            laser.start()
            reply(id, true, "")
        case "shoot":
            reply(id, laser.shoot(), "")
        case "laserOff":
            laser.stop()
            reply(id, true, "")
        case "ready":
            laser.resume()
            reply(id, true, "")
        default:
            reply(id, false, "")
        }
    }

    private func share(_ items: [(String, String)], done: @escaping (Bool) -> Void) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var urls: [URL] = []
        for (name, base64) in items {
            let safe = name.replacingOccurrences(of: "/", with: " ")
            let url = folder.appendingPathComponent(safe)
            guard !safe.isEmpty, let data = Data(base64Encoded: base64) else { continue }
            do {
                try data.write(to: url, options: .atomic)
                urls.append(url)
            } catch {
                continue
            }
        }
        guard !urls.isEmpty, urls.count == items.count else {
            done(false)
            return
        }
        let sheet = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        present(sheet, animated: true) { done(true) }
    }
}
