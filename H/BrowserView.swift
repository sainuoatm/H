import SwiftUI
import WebKit

struct SniffedVideo: Identifiable, Hashable {
    let url: String
    var id: String { url }
    var isHLS: Bool { url.lowercased().contains(".m3u8") }
    var displayName: String {
        URL(string: url)?.lastPathComponent ?? url
    }
}

struct Bookmark: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    var url: String
}

@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKScriptMessageHandler {
    let id = UUID()
    let webView: WKWebView
    @Published var title: String = "新标签"
    @Published var urlText: String = ""
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var videos: [SniffedVideo] = []
    var onNavigate: ((String, String) -> Void)?

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let controller = WKUserContentController()
        config.userContentController = controller
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        controller.add(self, name: "videoSniffer")
        controller.addUserScript(WKUserScript(source: Self.snifferJS,
                                              injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: false))
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
    }

    func load(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let urlString: String
        if trimmed.contains("://") {
            urlString = trimmed
        } else if trimmed.contains(".") && !trimmed.contains(" ") {
            urlString = "https://" + trimmed
        } else {
            let q = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            urlString = "https://www.google.com/search?q=" + q
        }
        if let url = URL(string: urlString) {
            webView.load(URLRequest(url: url))
        }
    }

    func pausePageVideos() {
        webView.evaluateJavaScript(
            "document.querySelectorAll('video').forEach(function(v){try{v.pause()}catch(e){}})",
            completionHandler: nil)
    }

    // MARK: WKNavigationDelegate
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        videos = []
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        syncState()
        if let url = webView.url?.absoluteString {
            onNavigate?(webView.title ?? url, url)
        }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        syncState()
    }
    private func syncState() {
        title = webView.title?.isEmpty == false ? webView.title! : "新标签"
        urlText = webView.url?.absoluteString ?? ""
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    // MARK: 嗅探回调
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "videoSniffer", let raw = message.body as? String else { return }
        let lower = raw.lowercased()
        guard lower.contains(".m3u8") || lower.contains(".mp4") || lower.contains(".m4v") else { return }
        guard !videos.contains(where: { $0.url == raw }) else { return }
        videos.append(SniffedVideo(url: raw))
    }

    private static let snifferJS = """
    (function(){
      if (window.__hSniffer) return; window.__hSniffer = true;
      function report(u){
        try{
          if(!u || typeof u !== 'string') return;
          var abs = new URL(u, location.href).href;
          var low = abs.toLowerCase();
          if(low.indexOf('.m3u8')>=0 || low.indexOf('.mp4')>=0 || low.indexOf('.m4v')>=0){
            window.webkit.messageHandlers.videoSniffer.postMessage(abs);
          }
        }catch(e){}
      }
      function scan(){
        document.querySelectorAll('video').forEach(function(v){
          report(v.currentSrc); report(v.src);
          v.querySelectorAll('source').forEach(function(s){ report(s.src); });
        });
      }
      var ofetch = window.fetch;
      if(ofetch){ window.fetch = function(){ try{ report(arguments[0] && arguments[0].url || arguments[0]); }catch(e){} return ofetch.apply(this, arguments); }; }
      var oopen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function(m,u){ report(u); return oopen.apply(this, arguments); };
      new MutationObserver(scan).observe(document.documentElement,{childList:true,subtree:true});
      setInterval(scan, 2000);
      scan();
    })();
    """
}

struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

@MainActor
final class BrowserModel: ObservableObject {
    @Published var tabs: [BrowserTab] = []
    @Published var activeID: UUID?
    @Published var bookmarks: [Bookmark] = []
    @Published var history: [Bookmark] = []

    var active: BrowserTab? { tabs.first { $0.id == activeID } }

    init() {
        bookmarks = Self.load("bookmarks") ?? [
            Bookmark(title: "Google", url: "https://www.google.com"),
            Bookmark(title: "Bilibili", url: "https://www.bilibili.com"),
            Bookmark(title: "YouTube", url: "https://www.youtube.com"),
            Bookmark(title: "NicoNico", url: "https://www.nicovideo.jp"),
        ]
        history = Self.load("history") ?? []
        newTab()
    }

    func newTab(url: String? = nil) {
        let tab = BrowserTab()
        tab.onNavigate = { [weak self] title, url in
            self?.recordHistory(title: title, url: url)
        }
        tabs.append(tab)
        activeID = tab.id
        if let url { tab.load(url) }
    }

    func closeTab(_ tab: BrowserTab) {
        tabs.removeAll { $0.id == tab.id }
        if tabs.isEmpty { newTab() }
        if activeID == tab.id { activeID = tabs.last?.id }
    }

    func toggleBookmark(title: String, url: String) {
        if let i = bookmarks.firstIndex(where: { $0.url == url }) {
            bookmarks.remove(at: i)
        } else {
            bookmarks.append(Bookmark(title: title, url: url))
        }
        Self.save(bookmarks, key: "bookmarks")
    }

    private func recordHistory(title: String, url: String) {
        history.removeAll { $0.url == url }
        history.insert(Bookmark(title: title, url: url), at: 0)
        if history.count > 100 { history = Array(history.prefix(100)) }
        Self.save(history, key: "history")
    }

    private static func load(_ key: String) -> [Bookmark]? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode([Bookmark].self, from: data)
    }
    private static func save(_ items: [Bookmark], key: String) {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

struct BrowserView: View {
    @StateObject private var model = BrowserModel()
    @State private var addressText = ""
    @State private var showTabs = false
    @State private var showLibrary = false
    @State private var playingVideo: SniffedVideo?

    var body: some View {
        VStack(spacing: 0) {
            if let tab = model.active {
                ZStack(alignment: .trailing) {
                    WebViewContainer(webView: tab.webView)
                    if !tab.videos.isEmpty {
                        sniffButton(tab: tab)
                    }
                }
            }
            addressBar
            toolbar
        }
        .sheet(isPresented: $showTabs) { tabsSheet }
        .sheet(isPresented: $showLibrary) { librarySheet }
        .fullScreenCover(item: $playingVideo) { video in
            PlayerView(urlString: video.url,
                       referer: model.active?.webView.url?.absoluteString)
        }
        .onChange(of: model.activeID) { _, _ in
            addressText = model.active?.urlText ?? ""
        }
    }

    private func sniffButton(tab: BrowserTab) -> some View {
        Menu {
            ForEach(tab.videos) { video in
                Button {
                    tab.pausePageVideos()
                    playingVideo = video
                } label: {
                    Label("\(video.isHLS ? "M3U8" : "MP4") · \(video.displayName)",
                          systemImage: "play.circle")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "play.fill")
                Text("\(tab.videos.count)")
                    .font(.caption.bold())
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.accentColor, in: Capsule())
            .foregroundStyle(.white)
            .shadow(radius: 4)
        }
        .padding(.trailing, 12)
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            if model.active?.isLoading == true {
                ProgressView().controlSize(.small)
            }
            TextField("搜索或输入网址", text: $addressText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .onSubmit { model.active?.load(addressText) }
            if let tab = model.active, !tab.urlText.isEmpty {
                Button {
                    model.toggleBookmark(title: tab.title, url: tab.urlText)
                } label: {
                    Image(systemName: model.bookmarks.contains { $0.url == tab.urlText }
                          ? "star.fill" : "star")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    private var toolbar: some View {
        HStack {
            Button { model.active?.webView.goBack() } label: {
                Image(systemName: "chevron.left")
            }.disabled(model.active?.canGoBack != true)
            Spacer()
            Button { model.active?.webView.goForward() } label: {
                Image(systemName: "chevron.right")
            }.disabled(model.active?.canGoForward != true)
            Spacer()
            Button { model.active?.webView.reload() } label: {
                Image(systemName: "arrow.clockwise")
            }
            Spacer()
            Button { showLibrary = true } label: {
                Image(systemName: "book")
            }
            Spacer()
            Button { showTabs = true } label: {
                Image(systemName: "square.on.square")
                    .overlay(alignment: .topTrailing) {
                        Text("\(model.tabs.count)")
                            .font(.caption2.bold())
                            .offset(x: 8, y: -6)
                    }
            }
        }
        .font(.title3)
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
    }

    private var tabsSheet: some View {
        NavigationStack {
            List {
                ForEach(model.tabs) { tab in
                    Button {
                        model.activeID = tab.id
                        showTabs = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(tab.title).lineLimit(1)
                                Text(tab.urlText).font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if tab.id == model.activeID {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) { model.closeTab(tab) } label: {
                            Label("关闭", systemImage: "xmark")
                        }
                    }
                }
            }
            .navigationTitle("标签页")
            .toolbar {
                Button {
                    model.newTab()
                    showTabs = false
                } label: { Image(systemName: "plus") }
            }
        }
    }

    private var librarySheet: some View {
        NavigationStack {
            List {
                Section("书签") {
                    ForEach(model.bookmarks) { item in
                        Button(item.title) {
                            model.active?.load(item.url)
                            showLibrary = false
                        }
                    }
                    .onDelete { model.bookmarks.remove(atOffsets: $0) }
                }
                Section("历史") {
                    ForEach(model.history.prefix(30)) { item in
                        Button {
                            model.active?.load(item.url)
                            showLibrary = false
                        } label: {
                            VStack(alignment: .leading) {
                                Text(item.title).lineLimit(1)
                                Text(item.url).font(.caption)
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
            .navigationTitle("书签与历史")
        }
    }
}
