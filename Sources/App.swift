import UIKit
import WebKit
import UniformTypeIdentifiers

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds)
        window?.rootViewController = UINavigationController(rootViewController: Browser())
        window?.makeKeyAndVisible()
        return true
    }
}

final class Tab: NSObject, WKWebExtensionTab {
    let web: WKWebView
    weak var owner: Browser?
    init(web: WKWebView, owner: Browser) { self.web = web; self.owner = owner }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { web }
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { owner }
}

final class Browser: UIViewController, WKNavigationDelegate, WKUIDelegate, UITextFieldDelegate,
                     UIDocumentPickerDelegate, WKWebExtensionControllerDelegate, WKWebExtensionWindow {
    let extensions = WKWebExtensionController()
    var tabs: [Tab] = []
    var current = 0
    let address = UITextField()
    let holder = UIView()
    let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Extensions")

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        extensions.delegate = self
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        address.borderStyle = .roundedRect
        address.placeholder = "Search or enter address"
        address.keyboardType = .webSearch
        address.autocapitalizationType = .none
        address.autocorrectionType = .no
        address.delegate = self
        address.frame = CGRect(x: 0, y: 0, width: 600, height: 34)
        navigationItem.titleView = address

        holder.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(holder)
        NSLayoutConstraint.activate([
            holder.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            holder.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            holder.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            holder.trailingAnchor.constraint(equalTo: view.trailingAnchor)])

        let gap = UIBarButtonItem(systemItem: .flexibleSpace)
        func button(_ icon: String, _ action: Selector) -> UIBarButtonItem {
            UIBarButtonItem(image: UIImage(systemName: icon), style: .plain, target: self, action: action)
        }
        toolbarItems = [button("chevron.left", #selector(back)), gap,
                        button("chevron.right", #selector(forward)), gap,
                        button("square.on.square", #selector(showTabs)), gap,
                        button("puzzlepiece.extension", #selector(showExtensions))]
        navigationController?.isToolbarHidden = false

        extensions.didOpenWindow(self)
        newTab()
        Task {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files { await load(file) }
        }
    }

    // MARK: Tabs
    func newTab(_ url: URL = URL(string: "https://duckduckgo.com")!) {
        let config = WKWebViewConfiguration()
        config.webExtensionController = extensions
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        let tab = Tab(web: web, owner: self)
        tabs.append(tab)
        extensions.didOpenTab(tab)
        select(tabs.count - 1)
        web.load(URLRequest(url: url))
    }

    func select(_ i: Int) {
        let old = tabs.indices.contains(current) ? tabs[current] : nil
        current = i
        holder.subviews.forEach { $0.removeFromSuperview() }
        let web = tabs[i].web
        web.frame = holder.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(web)
        address.text = web.url?.absoluteString
        extensions.didActivateTab(tabs[i], previousActiveTab: old)
    }

    func closeTab() {
        let tab = tabs.remove(at: current)
        extensions.didCloseTab(tab, windowIsClosing: false)
        current = max(0, current - 1)
        if tabs.isEmpty { newTab() } else { select(current) }
    }

    @objc func back() { tabs[current].web.goBack() }
    @objc func forward() { tabs[current].web.goForward() }

    func sheet(_ title: String, _ actions: [UIAlertAction]) {
        let a = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        actions.forEach(a.addAction)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.popoverPresentationController?.sourceView = view
        a.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 60, width: 1, height: 1)
        present(a, animated: true)
    }

    @objc func showTabs() {
        var list = tabs.enumerated().map { i, t in
            UIAlertAction(title: t.web.title ?? "Tab \(i + 1)", style: .default) { _ in self.select(i) }
        }
        list.append(UIAlertAction(title: "New tab", style: .default) { _ in self.newTab() })
        list.append(UIAlertAction(title: "Close this tab", style: .destructive) { _ in self.closeTab() })
        sheet("Tabs", list)
    }

    func textFieldShouldReturn(_ field: UITextField) -> Bool {
        let text = (field.text ?? "").trimmingCharacters(in: .whitespaces)
        var url: URL?
        if text.contains("://") { url = URL(string: text) }
        else if text.contains("."), !text.contains(" ") { url = URL(string: "https://" + text) }
        if url == nil {
            var search = URLComponents(string: "https://duckduckgo.com/")!
            search.queryItems = [URLQueryItem(name: "q", value: text)]
            url = search.url
        }
        tabs[current].web.load(URLRequest(url: url!))
        field.resignFirstResponder()
        return true
    }

    // MARK: Navigation
    func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.allow) }
        if ["xpi", "crx", "zip"].contains(url.pathExtension.lowercased()), url.scheme == "https" {
            decisionHandler(.cancel)
            Task {
                do {
                    let (data, _) = try await URLSession.shared.data(from: url)
                    await install(data, name: url.deletingPathExtension().lastPathComponent)
                } catch { show(error.localizedDescription) }
            }
            return
        }
        // Firefox Add-ons only offers its download button to Firefox
        if action.targetFrame?.isMainFrame == true {
            let firefox = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:140.0) Gecko/20100101 Firefox/140.0"
            let wanted = url.host == "addons.mozilla.org" ? firefox : ""
            if web.customUserAgent != wanted { web.customUserAgent = wanted }
        }
        decisionHandler(.allow)
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        if web == tabs[current].web { address.text = web.url?.absoluteString }
    }

    func webView(_ web: WKWebView, createWebViewWith c: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { newTab(url) }
        return nil
    }

    // MARK: Extensions
    @objc func showExtensions() {
        var list = extensions.extensionContexts.map { context in
            UIAlertAction(title: context.webExtension.displayName ?? "Extension", style: .default) { _ in
                context.performAction(for: self.tabs[self.current])
            }
        }
        list.append(UIAlertAction(title: "Get Firefox add-ons", style: .default) { _ in
            self.newTab(URL(string: "https://addons.mozilla.org/firefox/")!)
        })
        list.append(UIAlertAction(title: "Install from Files", style: .default) { _ in
            let types = ["zip", "xpi", "crx"].compactMap { UTType(filenameExtension: $0) }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            picker.delegate = self
            self.present(picker, animated: true)
        })
        sheet("Extensions", list)
    }

    func documentPicker(_ picker: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let data = try? Data(contentsOf: url) else { return }
        Task { await install(data, name: url.deletingPathExtension().lastPathComponent) }
    }

    func install(_ data: Data, name: String) async {
        // A CRX file is a ZIP with a header in front, so skip to the ZIP part
        guard let start = data.range(of: Data([0x50, 0x4B, 0x03, 0x04]))?.lowerBound else {
            return show("That isn't an extension file.")
        }
        let file = folder.appendingPathComponent(name + ".zip")
        do {
            try data.subdata(in: start..<data.endIndex).write(to: file)
            let ext = try await WKWebExtension(resourceBaseURL: file)
            let wants = ext.requestedPermissions.map { $0.rawValue } + ext.allRequestedMatchPatterns.map { $0.string }
            let a = UIAlertController(title: "Install \(ext.displayName ?? name)?",
                                      message: "It can access: " + wants.joined(separator: ", "), preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
                try? FileManager.default.removeItem(at: file)
            })
            a.addAction(UIAlertAction(title: "Install", style: .default) { _ in
                Task { await self.load(file) }
            })
            present(a, animated: true)
        } catch {
            try? FileManager.default.removeItem(at: file)
            show(error.localizedDescription)
        }
    }

    func load(_ file: URL) async {
        do {
            let ext = try await WKWebExtension(resourceBaseURL: file)
            let context = WKWebExtensionContext(for: ext)
            context.uniqueIdentifier = file.deletingPathExtension().lastPathComponent
            ext.requestedPermissions.forEach { context.setPermissionStatus(.grantedExplicitly, for: $0) }
            ext.allRequestedMatchPatterns.forEach { context.setPermissionStatus(.grantedExplicitly, for: $0) }
            try extensions.load(context)
        } catch { show(error.localizedDescription) }
    }

    func show(_ message: String) {
        let a = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default))
        present(a, animated: true)
    }

    // MARK: What extensions can see
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { tabs[current] }
    func webExtensionController(_ c: WKWebExtensionController, openWindowsFor context: WKWebExtensionContext) -> [any WKWebExtensionWindow] { [self] }
    func webExtensionController(_ c: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { self }
    func webExtensionController(_ c: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if let popup = action.popupViewController { present(popup, animated: true) }
        completionHandler(nil)
    }
}
