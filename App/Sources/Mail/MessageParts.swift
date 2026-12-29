import SwiftUI
import WebKit
import HearthAPI
import HearthCache

// MARK: HTML mail in a sandbox

/// A message's HTML, prepared by `HTMLMail.prepare` (0.10.0, Roundcube's way): JavaScript off, a page with no storage,
/// remote content held back by the rewriting, the document's own policy AND a content rule list blocking every load
/// that would leave the device until the person allows it; `cid:` images fetched by the app (`hearth-cid:`), every link
/// tapped handed to the app, never followed in the view. The view is as tall as the mail and scrolls with the message.
/// With `-HearthCountRemote` (the UI tests) it reports how many network requests the page made (`onRemoteCount`).
struct HTMLMailView: UIViewRepresentable {
    let document: String
    let allowRemote: Bool
    /// The bytes and type of an inline image by its Content-ID.
    let inline: @MainActor (String) async -> (Data, String)?
    let onLink: @MainActor (URL) -> Void
    var onRemoteCount: (@MainActor (Int) -> Void)? = nil
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(context.coordinator.cid, forURLScheme: HTMLMail.cidScheme)
        config.dataDetectorTypes = []
        config.allowsInlineMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        let w = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 10), configuration: config)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.scrollView.backgroundColor = .clear
        w.scrollView.isScrollEnabled = false
        w.scrollView.bounces = false
        w.navigationDelegate = context.coordinator
        w.accessibilityIdentifier = "messageHTML"
        context.coordinator.observe(w)
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        context.coordinator.parent = self
        let key = "\(allowRemote)|\(document.count)|\(document.hashValue)"
        guard context.coordinator.loadedKey != key else { return }
        context.coordinator.loadedKey = key
        context.coordinator.load(w, document, block: !allowRemote, key: key)
    }

    static func dismantleUIView(_ w: WKWebView, coordinator: Coordinator) {
        coordinator.sizeObservation = nil
        w.navigationDelegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: HTMLMailView
        var loadedKey = ""
        var loading = false
        let cid: CidSchemeHandler
        var sizeObservation: NSKeyValueObservation?

        init(_ parent: HTMLMailView) {
            self.parent = parent
            let fetch = parent.inline
            cid = CidSchemeHandler(fetch: fetch)
        }

        /// The rule list on (blocked) or off (allowed) BEFORE the document loads, then the document.
        func load(_ w: WKWebView, _ document: String, block: Bool, key: String) {
            Task { @MainActor in
                let ucc = w.configuration.userContentController
                ucc.removeAllContentRuleLists()
                if block, let rules = await MailRules.get() { ucc.add(rules) }
                guard loadedKey == key else { return }   // a newer document came meanwhile
                loading = true
                w.loadHTMLString(document, baseURL: nil)
            }
        }

        func observe(_ w: WKWebView) {
            sizeObservation = w.scrollView.observe(\.contentSize, options: [.new]) { [weak self] sv, _ in
                let h = sv.contentSize.height
                Task { @MainActor in self?.grow(to: h) }
            }
        }

        func grow(to h: CGFloat) {
            guard h > 0, abs(h - parent.height) > 1 else { return }
            parent.height = h
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let url = action.request.url
            if action.navigationType == .linkActivated, let url {
                decisionHandler(.cancel)
                parent.onLink(url)
                return
            }
            // the document the app loads (about:blank with the HTML); nothing else replaces it
            if url == nil || url?.scheme == "about" || (loading && action.targetFrame?.isMainFrame == true && url?.scheme != "http" && url?.scheme != "https") {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            loading = false
            // the page's height (scripts of the app's own run with the page's scripts off)
            webView.evaluateJavaScript("Math.max(document.body.scrollHeight, document.documentElement.scrollHeight)") { [weak self] v, _ in
                if let n = v as? NSNumber { Task { @MainActor in self?.grow(to: CGFloat(n.doubleValue)) } }
            }
            guard parent.onRemoteCount != nil else { return }
            // what the page asked of the network: now, and again once late loads (fonts, backgrounds) had their time
            for delay in [0.3, 2.5, 6.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak webView] in
                    webView?.evaluateJavaScript(HTMLMail.countRemoteScript) { v, _ in
                        if let n = v as? NSNumber { Task { @MainActor in self?.parent.onRemoteCount?(n.intValue) } }
                    }
                }
            }
        }
    }
}

/// `hearth-cid:<content id>`: an inline image's bytes, fetched by the app (mail-attachment) when the page asks.
@MainActor
final class CidSchemeHandler: NSObject, WKURLSchemeHandler {
    let fetch: @MainActor (String) async -> (Data, String)?
    private var live = Set<ObjectIdentifier>()

    init(fetch: @escaping @MainActor (String) async -> (Data, String)?) { self.fetch = fetch }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let key = ObjectIdentifier(task)
        live.insert(key)
        guard let url = task.request.url, let id = HTMLMail.contentId(of: url) else {
            task.didFailWithError(URLError(.badURL)); live.remove(key); return
        }
        Task { @MainActor in
            let got = await fetch(id)
            guard live.contains(key) else { return }
            live.remove(key)
            if let (data, type) = got {
                task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: nil))
                task.didReceive(data)
                task.didFinish()
            } else {
                task.didFailWithError(URLError(.fileDoesNotExist))
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { live.remove(ObjectIdentifier(task)) }
}

/// The senders whose mail may load its images at once ("Always show images / from <sender>"), per account on this device.
enum RemoteImages {
    static func key(_ account: String) -> String { "remoteImages:\(account)" }
    static func allowed(_ sender: String?, account: String) -> Bool {
        guard let sender else { return false }
        return (UserDefaults.standard.stringArray(forKey: key(account)) ?? []).contains(sender)
    }
    static func allow(_ sender: String, account: String) {
        var list = UserDefaults.standard.stringArray(forKey: key(account)) ?? []
        if !list.contains(sender) { list.append(sender) }
        UserDefaults.standard.set(list, forKey: key(account))
    }
}

// MARK: attachments to the drive

/// Saving a message's attachments into the drive: the folder of Settings' "Attachment folder" (by default "Email
/// Attachments" at the top, made when missing), each under a free name -- the suite numbers a name taken ("a (2).pdf",
/// `on_conflict=rename`, hearthd 0.124.0); with an older suite, whose upload would replace the file, the app numbers
/// them itself -- big ones in parts; then "Open in Drive".
@MainActor
@Observable
final class AttachmentSaver {
    var busy: String?
    var progress: Double?
    var error: String?
    var saved: Saved?

    struct Saved: Identifiable {
        let id = UUID()
        let names: [String]
        let folder: String
        let chain: [DriveItem]
        var words: String {
            names.count == 1 ? String(localized: "\(names[0]) is in \(folder).") : String(localized: "\(names.count) files are in \(folder).")
        }
    }

    func save(_ atts: [MailAttachment], uid: Int64, mailbox: String, model: AppModel) async {
        guard let api = model.api, !atts.isEmpty, busy == nil else { return }
        error = nil
        busy = String(localized: "Finding the folder"); progress = nil
        defer { busy = nil; progress = nil }
        do {
            let chain: [DriveItem]
            if let picked = model.attachmentFolder {
                chain = picked
            } else {
                let id = try await api.driveFolder(named: AppModel.defaultAttachmentFolder)
                chain = [DriveItem(id: id, name: AppModel.defaultAttachmentFolder, isDir: true)]
            }
            let folderId = chain.last?.id
            let listing: DriveListing
            do { listing = try await api.driveList(id: folderId) }
            catch let e as APIError where e.status == 404 {
                throw APIError(status: 404, message: String(localized: "The attachment folder \(model.attachmentFolderName) is not in the drive any more: choose another in Settings."))
            }
            var taken = Set(listing.items.map(\.name))
            var names: [String] = []
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("att-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            for (i, a) in atts.enumerated() {
                let original = Files.safeName(a.name ?? "attachment-\(a.index)")
                let file = tmp.appendingPathComponent("\(i)-\(original)")
                _ = try await api.downloadAttachment(uid: uid, index: a.index, mailbox: mailbox, to: file)
                let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
                let big = size > singleUploadLimit
                // the suite numbers a name taken (hearthd 0.124.0 `on_conflict=rename`: no race with another upload);
                // an older suite replaces, so the app numbers it itself from the folder's listing
                let suiteRenames = big ? model.index.chunkedUploadTakesOnConflict : model.index.uploadTakesOnConflict
                let name = suiteRenames ? original : FileNames.free(original, taken: taken)
                busy = atts.count == 1 ? String(localized: "Saving \(name)") : String(localized: "Saving \(i + 1) of \(atts.count): \(name)")
                progress = nil
                var final = name
                if big {
                    guard model.index.hasChunkedUploads else {
                        throw APIError(status: 413, message: String(localized: "\(name) is over 64 MB and this suite takes no uploads in parts"))
                    }
                    let item = try await ChunkedUploader(api: api).upload(file: file, name: name, parent: folderId, onConflict: suiteRenames ? "rename" : nil) { p in
                        Task { @MainActor in self.progress = p }
                    }
                    if suiteRenames, !item.name.isEmpty { final = item.name }
                } else {
                    let r = try await api.driveUpload(parent: folderId, name: name, mimeType: a.type ?? Files.mimeType(for: file), file: file,
                                                      onConflict: suiteRenames ? "rename" : nil)
                    if suiteRenames, let n = r.items?.first?.name, !n.isEmpty { final = n }
                }
                try? FileManager.default.removeItem(at: file)
                taken.insert(final)
                names.append(final)
            }
            saved = Saved(names: names, folder: chain.last?.name ?? String(localized: "Drive"), chain: chain)
        } catch {
            self.error = shownMessage(error)
        }
    }
}
