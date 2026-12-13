// ============================================================================
// VibeCleaner —— 纯 AppKit，无需 Xcode / SwiftUI
// 用命令行工具里的 swiftc 即可编译，见 build.sh
//
// 功能：
//  - 扫描多种缓存位置，结果按大小排序
//  - 把 ~/Library/Containers/<UUID> 等目录映射为真实 App 名称和图标
//  - 搜索 / 类别 / 最小体积 过滤
//  - 勾选后清理；双击或右键可在访达中显示
// ============================================================================
import AppKit
import Foundation

// MARK: - 基础工具

func formatSize(_ bytes: Int64) -> String {
    if bytes <= 0 { return "0 KB" }
    return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

func shortPath(_ p: String) -> String {
    let home = NSHomeDirectory()
    if p == home { return "~" }
    if p.hasPrefix(home + "/") { return "~" + String(p.dropFirst(home.count)) }
    return p
}

enum Cat {
    static let appCaches = L10n.t("应用缓存", "App Caches")
    static let sandbox = L10n.t("沙盒应用缓存", "Sandboxed App Caches")
    static let browser = L10n.t("浏览器", "Browsers")
    static let state = L10n.t("窗口恢复状态", "Saved Window States")
    static let temp = L10n.t("临时文件", "Temporary Files")
    static let device = L10n.t("设备与备份", "Devices & Backups")
    static let system = L10n.t("系统缓存", "System Caches")
    static let trash = L10n.t("废纸篓", "Trash")
}

enum CleanMode {
    case contents               // 清空目录内容（保留目录本身）
    case oldFiles(days: Int)    // 只删除 N 天未修改的文件
}

enum PostCleanAction {
    case none
    case resetQuickLook
}

func hasSignificantClones(reclaimable: Int64, logical: Int64) -> Bool {
    return logical > reclaimable + 102_400 && Double(logical) > Double(reclaimable) * 1.05
}

func cloneNote(reclaimable: Int64, logical: Int64) -> String? {
    guard hasSignificantClones(reclaimable: reclaimable, logical: logical) else { return nil }
    return L10n.t("含克隆 \(formatSize(logical))", "\(formatSize(logical)) w/ clones")
}

func cloneTooltip(reclaimable: Int64, logical: Int64) -> String? {
    guard hasSignificantClones(reclaimable: reclaimable, logical: logical) else { return nil }
    return L10n.t(
        "预计可释放：\(formatSize(reclaimable))\n含 APFS 克隆逻辑大小：\(formatSize(logical))（其余块与磁盘其他文件共享）",
        "Est. reclaimable: \(formatSize(reclaimable))\nLogical size w/ APFS clones: \(formatSize(logical)) (other blocks shared elsewhere)"
    )
}

// MARK: - 数据模型

final class CacheEntry {
    let name: String
    let identifier: String
    let category: String
    let paths: [URL]
    let mode: CleanMode
    let appURL: URL?
    let symbol: String?
    let deletable: Bool
    let requiresAdmin: Bool
    let postCleanAction: PostCleanAction
    let isTMSnapshots: Bool
    let revealURL: URL
    private(set) var searchText: String
    var labels: [String: String] = [:]   // 路径 -> 详情里显示的名称（多路径合并条目用）
    var excluded: [String] = []          // 体积计算、清理、详情都跳过的子路径（已由别的条目单独负责，避免重复计算）
    var size: Int64 = 0                  // 去重后的预计可释放物理空间
    var logicalSize: Int64 = 0           // 未去重的分配逻辑体积（同访达“显示简介”）
    var snapshotNames: [String] = []     // 时间机器本地快照名称列表
    var snapshotCount: Int { return snapshotNames.count }
    var restricted = false
    var selected = false          // 默认全不选，由用户自己勾
    /// 详情条目：多路径条目为各路径；单路径条目为其直接子项（展开时懒加载）
    var items: [CacheItem]? = nil
    var itemsAreChildren = false
    lazy var expandable: Bool = {
        if isTMSnapshots { return false }
        if paths.count > 1 { return true }
        var isDir: ObjCBool = false
        guard let p = paths.first, FileManager.default.fileExists(atPath: p.path, isDirectory: &isDir) else { return false }
        return isDir.boolValue
    }()

    init(name: String, identifier: String, category: String, paths: [URL],
         mode: CleanMode = .contents, appURL: URL? = nil, symbol: String? = nil,
         deletable: Bool = true, requiresAdmin: Bool = false,
         postCleanAction: PostCleanAction = .none, isTMSnapshots: Bool = false,
         snapshotNames: [String] = [], revealURL: URL? = nil) {
        self.name = name
        self.identifier = identifier
        self.category = category
        self.paths = paths
        self.mode = mode
        self.appURL = appURL
        self.symbol = symbol
        self.deletable = deletable
        self.requiresAdmin = requiresAdmin
        self.postCleanAction = postCleanAction
        self.isTMSnapshots = isTMSnapshots
        self.snapshotNames = snapshotNames
        self.revealURL = revealURL ?? (paths.first ?? URL(fileURLWithPath: "/"))
        let joined = paths.map { $0.path }.joined(separator: " ")
        self.searchText = (name + " " + identifier + " " + category + " " + joined).lowercased()
    }

    var locationText: String {
        if isTMSnapshots {
            return L10n.t("APFS 本地快照（需管理员）", "APFS local snapshots (Admin)")
        }
        let base = paths.count > 1 ? shortPath(revealURL.path) : shortPath(paths.first?.path ?? "")
        var parts = [base]
        if requiresAdmin { parts.append(L10n.t("需管理员", "Admin")) }
        if !deletable { parts.append(L10n.t("仅查看", "Read-only")) }
        if let note = cloneNote(reclaimable: size, logical: logicalSize) { parts.append(note) }
        return parts.joined(separator: " · ")
    }

    var sortPath: String { return paths.first?.path ?? "" }

    var hasVisibleContent: Bool {
        return size > 0 || logicalSize > 0 || restricted || snapshotCount > 0
    }

    func setLabels(_ l: [String: String]) {
        labels = l
        searchText += " " + l.values.joined(separator: " ").lowercased()
    }

    func itemName(for url: URL) -> String {
        if let n = labels[url.path] { return n }
        let base = revealURL.path + "/"
        if url.path.hasPrefix(base) { return String(url.path.dropFirst(base.count)) }
        return shortPath(url.path)
    }

    /// 写入扫描结果；多路径条目据此生成详情条目
    func apply(size: Int64, logicalSize: Int64, denied: Bool, parts: [SizeCalculator.Part]) {
        self.size = size
        self.logicalSize = logicalSize
        self.restricted = denied
        if paths.count > 1 {
            itemsAreChildren = false
            var list: [CacheItem] = []
            for part in parts where part.size > 0 || part.logicalSize > 0 || part.denied {
                let it = CacheItem(url: part.url, name: itemName(for: part.url), size: part.size,
                                   logicalSize: part.logicalSize, selected: selected, entry: self, restricted: part.denied)
                list.append(it)
            }
            list.sort { $0.size > $1.size }
            items = list
        } else {
            items = nil
            itemsAreChildren = true
        }
    }

    var checkState: NSControl.StateValue {
        if let items = items, !items.isEmpty {
            let st = items.map { $0.checkState }
            if st.allSatisfy({ $0 == .on }) { return .on }
            if st.allSatisfy({ $0 == .off }) { return .off }
            return .mixed
        }
        return selected ? .on : .off
    }

    func setChecked(_ on: Bool) {
        selected = on
        items?.forEach { $0.setAll(on) }
    }

    func syncSelected() {
        if let items = items, !items.isEmpty { selected = items.contains { $0.checkState != .off } }
    }

    var selectedSize: Int64 {
        guard let items = items, !items.isEmpty else { return selected ? size : 0 }
        if items.allSatisfy({ $0.checkState == .on }) { return size }
        return items.reduce(Int64(0)) { $0 + $1.selectedSize }
    }
}

final class CacheItem {
    let url: URL
    let name: String
    var size: Int64
    var logicalSize: Int64
    var selected: Bool
    var restricted: Bool
    var isDir = true
    weak var entry: CacheEntry?
    weak var parent: CacheItem?          // 子级条目指向其父级条目
    var depth = 1                        // 1 = 条目下的一级子项；支持按需逐级展开至最多 8 层
    var children: [CacheItem]? = nil     // 展开时才加载

    /// 是不是可以再展开：支持最多 8 层真目录（不跟随符号链接），且所属条目是「清空内容」模式
    lazy var expandable: Bool = {
        guard depth < 8, let e = entry, case .contents = e.mode else { return false }
        var d: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &d), d.boolValue else { return false }
        return (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
    }()

    /// 有已加载的子项时递归由子项推出勾选状态（全选 / 部分 / 全不选）
    var checkState: NSControl.StateValue {
        if let ch = children, !ch.isEmpty {
            let st = ch.map { $0.checkState }
            if st.allSatisfy({ $0 == .on }) { return .on }
            if st.allSatisfy({ $0 == .off }) { return .off }
            return .mixed
        }
        return selected ? .on : .off
    }

    func setAll(_ on: Bool) {
        selected = on
        children?.forEach { $0.setAll(on) }
    }

    func syncAncestors() {
        var cur = parent
        while let p = cur {
            p.selected = p.children?.contains { $0.checkState != .off } ?? false
            cur = p.parent
        }
        entry?.syncSelected()
    }

    var selectedSize: Int64 {
        if let ch = children, !ch.isEmpty {
            switch checkState {
            case .on: return max(0, size)
            case .off: return 0
            default: return ch.reduce(Int64(0)) { $0 + $1.selectedSize }
            }
        }
        return selected ? max(0, size) : 0
    }

    init(url: URL, name: String, size: Int64, logicalSize: Int64 = 0, selected: Bool, entry: CacheEntry, restricted: Bool = false) {
        self.url = url
        self.name = name
        self.size = size
        self.logicalSize = logicalSize
        self.selected = selected
        self.entry = entry
        self.restricted = restricted
    }
}

// MARK: - App 名称 / 图标解析

struct AppInfo {
    let url: URL
    let name: String
}

final class AppResolver {
    private var byID: [String: AppInfo] = [:]
    private var byName: [String: AppInfo] = [:]
    private var lsCache: [String: AppInfo] = [:]
    private var lsMiss: Set<String> = []

    init() {
        let home = NSHomeDirectory()
        let dirs: [(String, Int)] = [
            ("/Applications", 1),
            ("/Applications/Utilities", 0),
            ("/System/Applications", 0),
            ("/System/Applications/Utilities", 0),
            ("/System/Library/CoreServices", 0),
            ("/System/Library/CoreServices/Applications", 0),
            (home + "/Applications", 1)
        ]
        for (d, depth) in dirs { scan(dir: d, depth: depth) }
    }

    private func scan(dir: String, depth: Int) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: dir) else { return }
        for item in items {
            let path = dir + "/" + item
            if item.hasSuffix(".app") {
                register(URL(fileURLWithPath: path))
            } else if depth > 0 {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                    scan(dir: path, depth: depth - 1)
                }
            }
        }
    }

    private static func makeInfo(_ url: URL) -> AppInfo {
        var name = FileManager.default.displayName(atPath: url.path)
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        return AppInfo(url: url, name: name)
    }

    private func register(_ url: URL) {
        let info = AppResolver.makeInfo(url)
        let bundle = Bundle(url: url)
        if let id = bundle?.bundleIdentifier, byID[id] == nil { byID[id] = info }
        var keys: [String] = [info.name, url.deletingPathExtension().lastPathComponent]
        if let n = bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String { keys.append(n) }
        for k in keys {
            let l = k.lowercased()
            if byName[l] == nil { byName[l] = info }
        }
    }

    /// 通过 LaunchServices 按 bundle id 查找（覆盖安装在非标准位置的 App）
    private func launchServicesLookup(_ id: String) -> AppInfo? {
        if let c = lsCache[id] { return c }
        if lsMiss.contains(id) { return nil }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            let info = AppResolver.makeInfo(url)
            lsCache[id] = info
            return info
        }
        lsMiss.insert(id)
        return nil
    }

    /// com.foo.App.Helper.Extension -> 依次去掉末尾的组件，直到找到对应 App
    private func lookupID(_ id: String) -> AppInfo? {
        var comps = id.split(separator: ".").map { String($0) }
        if comps.count < 2 { return nil }
        while comps.count >= 2 {
            let cur = comps.joined(separator: ".")
            if let a = byID[cur] { return a }
            if let a = launchServicesLookup(cur) { return a }
            comps.removeLast()
        }
        return nil
    }

    func resolve(_ raw: String) -> AppInfo? {
        var keys = [raw]
        if raw.hasPrefix("group.") { keys.append(String(raw.dropFirst(6))) }
        if let r = raw.range(of: "^[A-Z0-9]{10}\\.", options: .regularExpression) {
            keys.append(String(raw[r.upperBound...]))
        }
        for k in keys {
            if let a = byName[k.lowercased()] { return a }
            if let a = lookupID(k) { return a }
        }
        return nil
    }
}

// MARK: - 扫描：收集缓存条目

let chromiumBrowsers: [(id: String, name: String, rel: String)] = [
    ("com.google.Chrome", "Google Chrome", "Google/Chrome"),
    ("com.google.Chrome.beta", "Google Chrome Beta", "Google/Chrome Beta"),
    ("com.google.Chrome.canary", "Google Chrome Canary", "Google/Chrome Canary"),
    ("org.chromium.Chromium", "Chromium", "Chromium"),
    ("com.microsoft.edgemac", "Microsoft Edge", "Microsoft Edge"),
    ("com.brave.Browser", "Brave", "BraveSoftware/Brave-Browser"),
    ("com.vivaldi.Vivaldi", "Vivaldi", "Vivaldi"),
    ("company.thebrowser.Browser", "Arc", "Arc/User Data"),
    ("com.operasoftware.Opera", "Opera", "com.operasoftware.Opera"),
    ("com.operasoftware.Opera", "Opera", "Opera Software/Opera Stable")
]

final class CacheScanner {
    private let fm = FileManager.default
    private let home = NSHomeDirectory()
    private let resolver = AppResolver()
    private(set) var warnings: [String] = []

    private let browserIDs = ["com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.apple.WebKit",
                              "com.google.Chrome", "org.chromium.Chromium", "com.microsoft.edgemac",
                              "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
                              "com.operasoftware.Opera", "org.mozilla.firefox"]

    /// 浏览器（含沙盒里的 Safari 及 WebKit）统一归入「浏览器」
    private func categoryFor(_ id: String, _ base: String) -> String {
        for b in browserIDs where id == b || id.hasPrefix(b + ".") { return Cat.browser }
        return base
    }



    /// 同一浏览器的多个条目（如 Safari 的 Caches 与沙盒容器、Opera 双路径）合并成一项
    private func mergeBrowserEntries(_ list: [CacheEntry]) -> [CacheEntry] {
        var result: [CacheEntry] = []
        var index: [String: Int] = [:]
        for e in list {
            guard e.category == Cat.browser else { result.append(e); continue }
            if let i = index[e.identifier] {
                let m = result[i]
                var seen = Set(m.paths.map { $0.path })
                var mergedPaths = m.paths
                for p in e.paths where seen.insert(p.path).inserted { mergedPaths.append(p) }
                let merged = CacheEntry(name: m.name, identifier: m.identifier, category: Cat.browser,
                                        paths: mergedPaths, appURL: m.appURL ?? e.appURL,
                                        symbol: m.symbol ?? e.symbol, revealURL: m.revealURL)
                merged.excluded = Array(Set(m.excluded + e.excluded))
                result[i] = merged
            } else {
                index[e.identifier] = result.count
                result.append(e)
            }
        }
        return result
    }

    private func exists(_ url: URL) -> Bool { return fm.fileExists(atPath: url.path) }

    private func children(of path: String) -> [URL] {
        do {
            return try fm.contentsOfDirectory(at: URL(fileURLWithPath: path),
                                              includingPropertiesForKeys: nil, options: [])
        } catch {
            if fm.fileExists(atPath: path) { warnings.append(path) }
            return []
        }
    }

    /// 读取 Containers / Group Containers 下的元数据，得到真实 bundle identifier
    private func containerIdentifier(_ dir: URL) -> String? {
        let p = dir.appendingPathComponent(".com.apple.containermanagerd.metadata.plist")
        guard let data = try? Data(contentsOf: p),
              let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = obj as? [String: Any] else { return nil }
        return dict["MCMMetadataIdentifier"] as? String
    }

    /// 返回 (显示名, 标识, App 路径)
    private func describe(raw: String, identifier: String?) -> (name: String, ident: String, app: URL?) {
        var keys: [String] = []
        if let i = identifier { keys.append(i) }
        keys.append(raw)
        for k in keys {
            if let app = resolver.resolve(k) { return (app.name, k, app.url) }
        }
        if let i = identifier, i != raw { return (i, raw, nil) }
        return (raw, identifier ?? raw, nil)
    }

    // MARK: 深度发现（Application Support / Containers / Group Containers 里藏得较深的缓存）

    /// 名字本身就足以说明是缓存的目录
    private static let deepDistinct: Set<String> = ["CEFCache", "v8-compile-cache", "CachedData", "CachedExtensions",
        "CachedExtensionVSIXs", "CachedProfilesData", "Crashpad", "BaimiaoImageCache", "mapcache", "_img_cache",
        "crx_cache", "UpdateCache", "update_cache", "UpdaterCache", "PendingUpdates"]
    /// Chromium 系缓存目录：名字太通用，必须与 Chromium 用户数据目录里的标志性文件 / 目录同级才算
    private static let deepChromium: Set<String> = ["Cache", "Code Cache", "GPUCache", "DawnCache", "GrShaderCache",
        "ShaderCache", "GraphiteDawnCache", "DawnWebGPUCache", "DawnGraphiteCache"]
    private static let chromiumMarkers: Set<String> = ["Local Storage", "Session Storage", "Cookies", "Preferences",
        "Local State", "Service Worker", "IndexedDB", "Network", "blob_storage", "Trust Tokens", "DIPS"]
    /// 按路径结尾匹配（均为小写）
    private static let deepSuffixes = ["/postbox/media/cache", "/qing/filecache", "/cef/cache",
        "/updates/downloadsessions", "/updates/cache", "/updater/pending"]
    /// 不进入的目录：聊天记录、登录状态、数据库、虚拟机、依赖等
    private static let deepPrune: Set<String> = ["db_storage", "msg", "business", "WebsiteData", "HTTPStorages",
        "WebExtensions", "AppExtensions", "IndexedDB", "Local Storage", "Session Storage", "Bottles", "drive_c",
        "node_modules", ".git", "Photos Library.photoslibrary"]
    /// 已确认可以收的应用（容器 / 目录名）；其余新发现的应用只列出，默认不勾选
    private static let deepKnown: [String] = ["com.tencent.xinWeChat", "com.tencent.qq", "com.tencent.qqexdoc",
        "com.tencent.qqexminiprogram", "com.baidu.netdisk", "com.kingsoft.wpsoffice.mac", "com.netease.163music",
        "com.uzero.ocrrec", "com.apple.Safari.WebApp", "ru.keepcoder.Telegram", "com.ruanmei.ithome",
        "net.colorfulclouds.app.pro", "aDrive", "Code", "Clidex", "Codex",
        "groups.com.apple.podcasts", "@deepseek-ai"]

    private func isKnownDeep(_ s: String) -> Bool {
        // Group Containers 的名字前面带 10 位团队 ID（如 6N38VWS5BX.ru.keepcoder.Telegram），匹配前先去掉
        var name = s
        if let r = name.range(of: "^[A-Z0-9]{10}\\.", options: .regularExpression) { name.removeSubrange(r) }
        return CacheScanner.deepKnown.contains { name == $0 || name.hasPrefix($0 + ".") }
    }

    private func matchesDeep(_ path: String, name: String, parent: String, siblings: Set<String>) -> Bool {
        if CacheScanner.deepDistinct.contains(name) { return true }
        if CacheScanner.deepChromium.contains(name), !siblings.isDisjoint(with: CacheScanner.chromiumMarkers) { return true }
        if (name == "CacheStorage" || name == "ScriptCache") && (parent == "Service Worker" || parent == "WebStorage") { return true }
        let lower = path.lowercased()
        for suffix in CacheScanner.deepSuffixes where lower.hasSuffix(suffix) { return true }
        let comps = path.split(separator: "/").map(String.init)
        let n = comps.count
        // Safari 网页 App 等嵌套容器：.../Containers/<子容器>/Library/Caches（顶层容器的 Data/Library/Caches 由第 2 步负责）
        if name == "Caches", n >= 4, comps[n - 2] == "Library", comps[n - 3] != "Data", comps[n - 4] == "Containers" { return true }
        // 微信：xwechat_files/<账号>/cache
        if name == "cache", n >= 3, comps[n - 3] == "xwechat_files" { return true }
        return false
    }

    /// 从 root 往下找缓存目录（深度 ≤ 10；总目录数受 budget 限制；不跟随符号链接；命中后不再深入）
    private func deepFind(from root: URL, budget: inout Int, warns: inout [String]) -> [URL] {
        var found: [URL] = []
        var stack: [(URL, Int)] = [(root, 0)]
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        while let (dir, depth) = stack.popLast() {
            if budget <= 0 { break }
            budget -= 1
            let kids: [URL]
            do {
                kids = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [])
            } catch {
                if fm.fileExists(atPath: dir.path) { warns.append(dir.path) }
                continue
            }
            let names = Set(kids.map { $0.lastPathComponent })
            for k in kids {
                guard let v = try? k.resourceValues(forKeys: Set(keys)),
                      v.isDirectory == true, v.isSymbolicLink != true else { continue }
                let n = k.lastPathComponent
                if matchesDeep(k.path, name: n, parent: dir.lastPathComponent, siblings: names) {
                    found.append(k)
                    continue
                }
                if CacheScanner.deepPrune.contains(n) { continue }
                if depth + 1 <= 10 { stack.append((k, depth + 1)) }
            }
        }
        return found
    }

    private func discoverDeep(into out: inout [CacheEntry]) {
        let lib = home + "/Library"
        let claimed = out.flatMap { $0.paths.map { $0.path } }
        func isClaimed(_ p: String) -> Bool {
            for c in claimed where p == c || p.hasPrefix(c + "/") || c.hasPrefix(p + "/") { return true }
            return false
        }

        struct Root { let base: URL; let key: String; let ident: String; let category: String }
        var roots: [Root] = []
        for dir in children(of: lib + "/Containers") {
            let ident = containerIdentifier(dir) ?? dir.lastPathComponent
            roots.append(Root(base: dir.appendingPathComponent("Data"), key: dir.lastPathComponent, ident: ident, category: Cat.sandbox))
        }
        for dir in children(of: lib + "/Group Containers") {
            let ident = containerIdentifier(dir) ?? dir.lastPathComponent
            roots.append(Root(base: dir, key: dir.lastPathComponent, ident: ident, category: Cat.appCaches))
        }
        let skipSupport: Set<String> = ["Google", "Chromium", "Microsoft Edge", "BraveSoftware", "Vivaldi", "Arc",
                                        "com.operasoftware.Opera", "Opera Software", "Firefox",
                                        "CrossOver", "MobileSync", "Adobe"]
        for dir in children(of: lib + "/Application Support") where !skipSupport.contains(dir.lastPathComponent) {
            roots.append(Root(base: dir, key: dir.lastPathComponent, ident: dir.lastPathComponent, category: Cat.appCaches))
        }

        // 各根目录互相独立，并行遍历（这是扫描最慢的一步）；每个根各有 100_000 个目录的预算
        var results = [(found: [URL], warns: [String])](repeating: ([], []), count: roots.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: roots.count) { i in
            let r = roots[i]
            // 根必须是真目录（Application Support 下还有 .DS_Store 等文件；符号链接不跟随）
            guard let rv = try? r.base.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  rv.isDirectory == true, rv.isSymbolicLink != true else { return }
            var budget = 100_000
            var w: [String] = []
            let f = deepFind(from: r.base, budget: &budget, warns: &w)
            lock.lock(); results[i] = (f, w); lock.unlock()
        }
        for (i, r) in roots.enumerated() {
            warnings.append(contentsOf: results[i].warns)
            let found = results[i].found.filter { !isClaimed($0.path) }
            if found.isEmpty { continue }
            let rootKnown = isKnownDeep(r.key) || isKnownDeep(r.ident)

            // 嵌套容器（如 Safari 网页 App）按子容器分组，其余归到根应用
            var groups: [String: [URL]] = [:]
            let prefix = r.base.path + "/"
            for u in found {
                var sub = ""
                if u.path.hasPrefix(prefix) {
                    let rel = String(u.path.dropFirst(prefix.count))
                    if rel.hasPrefix("Library/Containers/") {
                        let parts = rel.split(separator: "/", omittingEmptySubsequences: true)
                        if parts.count > 2 { sub = String(parts[2]) }
                    }
                }
                groups[sub, default: []].append(u)
            }
            for sub in groups.keys.sorted() {
                let urls = groups[sub]!.sorted { $0.path < $1.path }
                var name: String
                var ident = r.ident
                var app: URL? = nil
                var reveal = r.base
                var category: String
                if sub.isEmpty {
                    let d = describe(raw: r.key, identifier: r.ident)
                    name = d.name
                    app = d.app
                    category = categoryFor(r.ident, r.category)
                } else {
                    let subDir = r.base.appendingPathComponent("Library/Containers/" + sub)
                    let subIdent = containerIdentifier(subDir) ?? sub
                    let d = describe(raw: sub, identifier: subIdent)
                    let tag = String((sub.split(separator: ".").last ?? Substring(sub)).prefix(8))
                    if r.key.hasPrefix("com.apple.Safari.WebApp") {
                        name = (d.app != nil ? d.name : "Web App") + L10n.t("（网页 App）", " (Web App)")
                    } else {
                        name = d.name + L10n.t("（嵌套容器 · \(tag)）", " (Nested Container · \(tag))")
                    }
                    app = d.app
                    ident = subIdent
                    reveal = subDir
                    category = categoryFor(subIdent, categoryFor(r.ident, r.category))
                }
                if !rootKnown { name += L10n.t("（新发现）", " (Discovered)") }
                let e = CacheEntry(name: name, identifier: "deep:" + r.key + (sub.isEmpty ? "" : "/" + sub),
                                   category: category, paths: urls, appURL: app,
                                   symbol: app == nil ? "macwindow" : nil, revealURL: reveal)
                _ = ident
                e.selected = false          // 默认全不选
                out.append(e)
            }
        }
    }

    static func listLocalSnapshots() -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        p.arguments = ["listlocalsnapshots", "/"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        do {
            try p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard let text = String(data: data, encoding: .utf8) else { return [] }
            return text.split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.hasPrefix("com.apple.") }
        } catch {
            return []
        }
    }

    func collect() -> [CacheEntry] {
        let collectStart = Date()
        var out: [CacheEntry] = []
        let lib = home + "/Library"
        let appSupport = lib + "/Application Support"

        // 1. ~/Library/Caches 下每个子目录一项（不再排除 CloudKit / bird / HomeKit，由用户按需勾选）
        var claimedRoots = Set<String>()
        for b in chromiumBrowsers where exists(URL(fileURLWithPath: lib + "/Caches/" + b.rel)) {
            claimedRoots.insert(String(b.rel.split(separator: "/")[0]))
        }
        for n in ["Firefox", "Mozilla"] where exists(URL(fileURLWithPath: lib + "/Caches/" + n)) {
            claimedRoots.insert(n)
        }
        for u in children(of: lib + "/Caches") {
            let n = u.lastPathComponent
            if n == ".DS_Store" || claimedRoots.contains(n) { continue }
            let d = describe(raw: n, identifier: nil)
            out.append(CacheEntry(name: d.name, identifier: d.ident, category: categoryFor(d.ident, Cat.appCaches),
                                  paths: [u], appURL: d.app))
        }

        // 2. 沙盒容器缓存（UUID 目录通过元数据映射回 App）+ 邮件附件下载缓存
        for dir in children(of: lib + "/Containers") {
            let c = dir.appendingPathComponent("Data/Library/Caches")
            guard exists(c) else { continue }
            let ident = containerIdentifier(dir) ?? dir.lastPathComponent
            let d = describe(raw: dir.lastPathComponent, identifier: ident)
            out.append(CacheEntry(name: d.name, identifier: d.ident, category: categoryFor(ident, Cat.sandbox),
                                  paths: [c], appURL: d.app))
        }
        let mailDL = URL(fileURLWithPath: lib + "/Containers/com.apple.mail/Data/Library/Mail Downloads")
        if exists(mailDL) {
            let mailApp = resolver.resolve("com.apple.mail")
            out.append(CacheEntry(name: L10n.t("邮件附件缓存", "Mail Attachment Cache"),
                                  identifier: "com.apple.mail.downloads", category: Cat.sandbox,
                                  paths: [mailDL], appURL: mailApp?.url, symbol: "envelope"))
        }

        // 3. App Group 容器缓存（按应用拆分为独立条目，便于按体积定位大头）
        for dir in children(of: lib + "/Group Containers") {
            let c = dir.appendingPathComponent("Library/Caches")
            guard exists(c) else { continue }
            let ident = containerIdentifier(dir) ?? dir.lastPathComponent
            let d = describe(raw: dir.lastPathComponent, identifier: ident)
            let cat = categoryFor(ident, Cat.appCaches)
            if cat == Cat.browser {
                out.append(CacheEntry(name: d.name, identifier: d.ident, category: Cat.browser,
                                      paths: [c], appURL: d.app))
            } else {
                out.append(CacheEntry(name: d.name + L10n.t("（App Group）", " (App Group)"),
                                      identifier: "group:" + d.ident, category: Cat.appCaches,
                                      paths: [c], appURL: d.app, symbol: "person.2"))
            }
        }

        // 4. 日志与崩溃报告
        var logPaths: [URL] = []
        var logLabels: [String: String] = [:]
        for u in children(of: lib + "/Logs") {
            logPaths.append(u)
            logLabels[u.path] = describe(raw: u.lastPathComponent, identifier: nil).name
        }
        for u in children(of: appSupport + "/CrashReporter") {
            logPaths.append(u)
            logLabels[u.path] = L10n.t("崩溃报告 ", "Crash Report ") + u.lastPathComponent
        }
        if !logPaths.isEmpty {
            let e = CacheEntry(name: L10n.t("日志与崩溃报告", "Logs & Crash Reports"), identifier: "LogsAndCrashReports", category: Cat.temp,
                               paths: logPaths, symbol: "doc.text",
                               revealURL: URL(fileURLWithPath: lib + "/Logs"))
            e.setLabels(logLabels)
            out.append(e)
        }

        // 5. 窗口恢复状态
        for u in children(of: lib + "/Saved Application State") {
            let n = u.lastPathComponent.replacingOccurrences(of: ".savedState", with: "")
            let d = describe(raw: n, identifier: nil)
            out.append(CacheEntry(name: d.name, identifier: d.ident, category: Cat.state,
                                  paths: [u], appURL: d.app))
        }

        // 6. 浏览器（Chromium 系：用户数据里的缓存 + ~/Library/Caches 下的磁盘缓存）
        let chromeSubs = ["Cache", "Code Cache", "GPUCache", "DawnCache", "GrShaderCache",
                          "ShaderCache", "GraphiteDawnCache", "DawnWebGPUCache", "DawnGraphiteCache", "Service Worker/CacheStorage",
                          "Service Worker/ScriptCache",
                          "component_crx_cache", "extensions_crx_cache"]
        for b in chromiumBrowsers {
            let base = URL(fileURLWithPath: appSupport + "/" + b.rel)
            var paths: [URL] = []
            if exists(base) {
                var profiles = [base, base.appendingPathComponent("Default"),
                                base.appendingPathComponent("Guest Profile")]
                for k in children(of: base.path) where k.lastPathComponent.hasPrefix("Profile ") {
                    profiles.append(k)
                }
                for p in profiles {
                    for s in chromeSubs {
                        let u = p.appendingPathComponent(s)
                        if exists(u) { paths.append(u) }
                    }
                }
            }
            let diskCache = URL(fileURLWithPath: lib + "/Caches/" + b.rel)
            if exists(diskCache) { paths.append(diskCache) }
            if paths.isEmpty { continue }
            let d = describe(raw: b.name, identifier: b.id)
            out.append(CacheEntry(name: d.app != nil ? d.name : b.name, identifier: b.id,
                                  category: Cat.browser, paths: paths, appURL: d.app,
                                  symbol: "globe", revealURL: exists(base) ? base : diskCache))
        }

        // Firefox
        let ffBase = appSupport + "/Firefox/Profiles"
        var ffPaths: [URL] = []
        for p in children(of: ffBase) {
            for s in ["cache2", "startupCache", "thumbnails", "OfflineCache", "jumpListCache"] {
                let u = p.appendingPathComponent(s)
                if exists(u) { ffPaths.append(u) }
            }
        }
        for n in ["Firefox", "Mozilla"] {
            let u = URL(fileURLWithPath: lib + "/Caches/" + n)
            if exists(u) { ffPaths.append(u) }
        }
        if !ffPaths.isEmpty {
            let d = describe(raw: "Firefox", identifier: "org.mozilla.firefox")
            let ffReveal = exists(URL(fileURLWithPath: ffBase)) ? ffBase : lib + "/Caches/Firefox"
            out.append(CacheEntry(name: d.app != nil ? d.name : "Firefox", identifier: "org.mozilla.firefox",
                                  category: Cat.browser, paths: ffPaths, appURL: d.app, symbol: "globe",
                                  revealURL: URL(fileURLWithPath: ffReveal)))
        }

        // 7. Electron / 桌面应用在 Application Support 里的内置缓存（按应用拆分为独立条目）
        let browserDirs: Set<String> = ["Google", "Chromium", "Microsoft Edge", "BraveSoftware", "Vivaldi",
                                        "Arc", "com.operasoftware.Opera", "Opera Software", "Firefox"]
        let appSubs = ["Cache", "Code Cache", "GPUCache", "DawnCache", "GrShaderCache", "ShaderCache",
                       "DawnWebGPUCache", "DawnGraphiteCache", "GraphiteDawnCache",
                       "CachedData", "CachedExtensions", "CachedExtensionVSIXs", "CachedProfilesData",
                       "v8-compile-cache", "Crashpad", "logs",
                       "Service Worker/CacheStorage", "Service Worker/ScriptCache"]
        let hints: [String: String] = [
            "Code": "com.microsoft.VSCode",
            "Code - Insiders": "com.microsoft.VSCodeInsiders",
            "Cursor": "com.todesktop.230313mzl4w4u92",
            "discord": "com.hnc.Discord",
            "Slack": "com.tinyspeck.slackmacgap",
            "Notion": "notion.id",
            "Figma": "com.figma.Desktop",
            "obsidian": "md.obsidian",
            "Spotify": "com.spotify.client"
        ]
        for dir in children(of: appSupport) {
            let n = dir.lastPathComponent
            if browserDirs.contains(n) { continue }
            var paths: [URL] = []
            for s in appSubs {
                let u = dir.appendingPathComponent(s)
                if exists(u) { paths.append(u) }
            }
            if paths.isEmpty { continue }
            let d = describe(raw: n, identifier: hints[n])
            out.append(CacheEntry(name: d.name + L10n.t("（内置缓存）", " (Built-in Cache)"),
                                  identifier: "app-support:" + d.ident, category: Cat.appCaches,
                                  paths: paths, appURL: d.app, symbol: "macwindow", revealURL: dir))
        }
        // Adobe 媒体缓存
        var adobe: [URL] = []
        for s in ["Media Cache Files", "Media Cache", "Peak Files"] {
            let u = URL(fileURLWithPath: appSupport + "/Adobe/Common/" + s)
            if exists(u) { adobe.append(u) }
        }
        if !adobe.isEmpty {
            out.append(CacheEntry(name: L10n.t("Adobe 媒体缓存", "Adobe Media Cache"),
                                  identifier: "com.adobe.mediacache", category: Cat.appCaches,
                                  paths: adobe, symbol: "film",
                                  revealURL: URL(fileURLWithPath: appSupport + "/Adobe/Common")))
        }
        // GoogleUpdater 更新缓存（Google/ 被 browserDirs 与 skipSupport 跳过，这里单独列出）
        let googleUpdaterCache = URL(fileURLWithPath: appSupport + "/Google/GoogleUpdater/crx_cache")
        if exists(googleUpdaterCache) {
            out.append(CacheEntry(name: L10n.t("GoogleUpdater 更新缓存", "GoogleUpdater Update Cache"),
                                  identifier: "com.google.GoogleUpdater.crx_cache", category: Cat.appCaches,
                                  paths: [googleUpdaterCache], symbol: "arrow.triangle.2.circlepath"))
        }

        // 8. 临时文件（不设时间限制）+ QuickLook 缩略图缓存
        let tmp = NSTemporaryDirectory()
        let tmpURL = URL(fileURLWithPath: tmp)
        if exists(tmpURL) {
            out.append(CacheEntry(name: L10n.t("应用临时文件", "App Temp Files"), identifier: "DARWIN_USER_TEMP_DIR",
                                  category: Cat.temp, paths: [tmpURL], symbol: "clock"))
        }
        let sysTmp = URL(fileURLWithPath: "/private/tmp")
        if exists(sysTmp) {
            out.append(CacheEntry(name: L10n.t("/tmp 临时文件", "/tmp Files"), identifier: "SYSTEM_TMP",
                                  category: Cat.temp, paths: [sysTmp], symbol: "clock"))
        }
        if tmp.hasSuffix("/T/") {
            let cachePath = String(tmp.dropLast(3)) + "/C/"
            let cacheURL = URL(fileURLWithPath: cachePath)
            if exists(cacheURL) {
                let qlURL = cacheURL.appendingPathComponent("com.apple.QuickLook.thumbnailcache")
                let userCacheEntry = CacheEntry(name: L10n.t("运行时缓存", "Runtime Caches"), identifier: "DARWIN_USER_CACHE_DIR",
                                                category: Cat.temp, paths: [cacheURL], symbol: "clock")
                if exists(qlURL) {
                    userCacheEntry.excluded.append(qlURL.path)
                    out.append(CacheEntry(name: L10n.t("QuickLook 缩略图缓存", "QuickLook Thumbnail Cache"),
                                          identifier: "com.apple.QuickLook.thumbnailcache", category: Cat.appCaches,
                                          paths: [qlURL], symbol: "eye", postCleanAction: .resetQuickLook))
                }
                out.append(userCacheEntry)
            }
        }

        // 9. 设备与备份（iOS 固件包 + 设备备份只读报告）
        var iosUpdates: [URL] = []
        for s in ["iPhone Software Updates", "iPad Software Updates", "iPod Software Updates"] {
            let u = URL(fileURLWithPath: lib + "/iTunes/" + s)
            if exists(u) { iosUpdates.append(u) }
        }
        if !iosUpdates.isEmpty {
            out.append(CacheEntry(name: L10n.t("iOS / iPadOS 固件更新包", "iOS / iPadOS Software Updates"),
                                  identifier: "com.apple.iTunes.SoftwareUpdates", category: Cat.device,
                                  paths: iosUpdates, symbol: "arrow.down.circle",
                                  revealURL: URL(fileURLWithPath: lib + "/iTunes")))
        }
        let iosBackup = URL(fileURLWithPath: appSupport + "/MobileSync/Backup")
        if exists(iosBackup) {
            out.append(CacheEntry(name: L10n.t("iOS 设备备份（仅查看）", "iOS Device Backups (Read-only)"),
                                  identifier: "com.apple.MobileSync.Backup", category: Cat.device,
                                  paths: [iosBackup], symbol: "iphone", deletable: false))
        }

        // 10. 系统级缓存与本地快照（扫描只读，勾选清理时按需请求管理员权限）
        for u in children(of: "/Library/Caches") {
            let n = u.lastPathComponent
            if n == ".DS_Store" { continue }
            let d = describe(raw: n, identifier: nil)
            out.append(CacheEntry(name: d.name, identifier: "sys-cache:" + d.ident, category: Cat.system,
                                  paths: [u], appURL: d.app, symbol: "gearshape", requiresAdmin: true))
        }
        let sysLogChildren = children(of: "/Library/Logs")
        if !sysLogChildren.isEmpty {
            var sysLogLabels: [String: String] = [:]
            for u in sysLogChildren { sysLogLabels[u.path] = u.lastPathComponent }
            let e = CacheEntry(name: L10n.t("系统诊断日志", "System Logs & Diagnostic Reports"),
                               identifier: "sys-logs", category: Cat.system,
                               paths: sysLogChildren, symbol: "doc.text",
                               requiresAdmin: true, revealURL: URL(fileURLWithPath: "/Library/Logs"))
            e.setLabels(sysLogLabels)
            out.append(e)
        }
        let sysUpdates = URL(fileURLWithPath: "/Library/Updates")
        if exists(sysUpdates) {
            out.append(CacheEntry(name: L10n.t("系统更新缓存", "System Update Cache"),
                                  identifier: "sys-updates", category: Cat.system,
                                  paths: [sysUpdates], symbol: "arrow.triangle.2.circlepath",
                                  requiresAdmin: true))
        }
        let snapshots = CacheScanner.listLocalSnapshots()
        if !snapshots.isEmpty {
            out.append(CacheEntry(name: L10n.t("时间机器本地快照", "Time Machine Local Snapshots"),
                                  identifier: "com.apple.TimeMachine.localsnapshots", category: Cat.system,
                                  paths: [], symbol: "clock.arrow.circlepath",
                                  requiresAdmin: true, isTMSnapshots: true, snapshotNames: snapshots,
                                  revealURL: URL(fileURLWithPath: "/")))
        }

        // 11. 废纸篓（用户废纸篓 + 外接磁盘废纸篓）
        let trash = URL(fileURLWithPath: home + "/.Trash")
        if exists(trash) {
            out.append(CacheEntry(name: L10n.t("废纸篓", "Trash"), identifier: "~/.Trash", category: Cat.trash,
                                  paths: [trash], symbol: "trash"))
        }
        let uidStr = String(getuid())
        for vol in children(of: "/Volumes") {
            guard let rv = try? vol.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  rv.isDirectory == true, rv.isSymbolicLink != true else { continue }
            let vt = vol.appendingPathComponent(".Trashes/" + uidStr)
            if exists(vt) {
                let vn = vol.lastPathComponent
                out.append(CacheEntry(name: L10n.t("废纸篓（\(vn)）", "Trash (\(vn))"),
                                      identifier: "trash:" + vn, category: Cat.trash,
                                      paths: [vt], symbol: "externaldrive"))
            }
        }

        let tp = Date()
        discoverDeep(into: &out)
        if CommandLine.arguments.contains("--timing") {
            FileHandle.standardError.write(String(format: "  before-deep %.2fs, deep %.2fs\n",
                tp.timeIntervalSince(collectStart), Date().timeIntervalSince(tp)).data(using: .utf8)!)
        }
        return mergeBrowserEntries(out)
    }
}

// MARK: - 体积计算与清理

/// 在后台线程跑一件事，调用方可以只等一小会儿：
/// 读取别的应用的容器目录时，macOS 偶尔会在内核 open() 里同步做权限检查并卡满 5 秒，这件事无法取消，只能不等它。
final class Future<T> {
    private let sem = DispatchSemaphore(value: 0)
    private var value: T?
    init(_ work: @escaping () -> T) {
        DispatchQueue.global(qos: .utility).async { self.value = work(); self.sem.signal() }
    }
    func wait(_ seconds: Double) -> T? {
        if sem.wait(timeout: .now() + seconds) == .timedOut { return nil }
        sem.signal()          // 允许之后再次 wait
        return value
    }
}

enum SizeCalculator {
    private static let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
                                                 .fileAllocatedSizeKey, .contentModificationDateKey]

    // <sys/attr.h> APFS clone attribute constants
    private static let attrCmnExtPrivateSize: UInt32 = 0x00000008
    private static let attrCmnExtCloneID: UInt32     = 0x00000100
    private static let attrCmnExtCloneRefcnt: UInt32 = 0x00001000
    private static let fsoptNoFollow: UInt32         = 0x00000001
    private static let fsoptAttrCmnExtended: UInt32  = 0x00000020

    typealias Part = (url: URL, size: Int64, logicalSize: Int64, denied: Bool)
    typealias Measure = (size: Int64, logicalSize: Int64, denied: Bool, parts: [Part])

    private struct CloneGroup {
        var seen: UInt32 = 0
        var refcnt: UInt32 = 0
        var sharedSize: Int64 = 0
    }

    private struct Accumulator {
        var privateTotal: Int64 = 0
        var logicalTotal: Int64 = 0
        var clones: [UInt64: CloneGroup] = [:]

        mutating func add(url: URL, allocSize: Int64) {
            logicalTotal += allocSize
            guard allocSize > 0 else { return }
            guard let info = SizeCalculator.apfsCloneInfo(for: url.path) else {
                privateTotal += allocSize
                return
            }
            if info.refcnt <= 1 || info.cloneID == 0 {
                privateTotal += allocSize
                return
            }
            let priv = min(allocSize, max(0, info.privateSize))
            let shared = max(0, allocSize - priv)
            privateTotal += priv
            var g = clones[info.cloneID] ?? CloneGroup(seen: 0, refcnt: info.refcnt, sharedSize: shared)
            g.seen += 1
            if info.refcnt > g.refcnt { g.refcnt = info.refcnt }
            if shared > g.sharedSize { g.sharedSize = shared }
            clones[info.cloneID] = g
        }

        mutating func merge(_ other: Accumulator) {
            privateTotal += other.privateTotal
            logicalTotal += other.logicalTotal
            for (cid, og) in other.clones {
                var g = clones[cid] ?? CloneGroup(seen: 0, refcnt: og.refcnt, sharedSize: og.sharedSize)
                g.seen += og.seen
                if og.refcnt > g.refcnt { g.refcnt = og.refcnt }
                if og.sharedSize > g.sharedSize { g.sharedSize = og.sharedSize }
                clones[cid] = g
            }
        }

        var reclaimable: Int64 {
            var total = privateTotal
            for (_, g) in clones where g.seen >= g.refcnt {
                total += g.sharedSize
            }
            return total
        }
    }

    private static func apfsCloneInfo(for path: String) -> (privateSize: Int64, cloneID: UInt64, refcnt: UInt32)? {
        var al = attrlist()
        al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        al.forkattr = attrCmnExtPrivateSize | attrCmnExtCloneID | attrCmnExtCloneRefcnt
        var buf = [UInt8](repeating: 0, count: 32)
        let opts = fsoptAttrCmnExtended | fsoptNoFollow
        let ret = path.withCString { cstr in
            buf.withUnsafeMutableBytes { raw in
                getattrlist(cstr, &al, raw.baseAddress, raw.count, opts)
            }
        }
        guard ret == 0 else { return nil }
        var length: UInt32 = 0
        var priv: UInt64 = 0
        var cid: UInt64 = 0
        var refcnt: UInt32 = 0
        buf.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            memcpy(&length, base, 4)
            guard length >= 24 else { return }
            memcpy(&priv, base.advanced(by: 4), 8)
            memcpy(&cid, base.advanced(by: 12), 8)
            memcpy(&refcnt, base.advanced(by: 20), 4)
        }
        guard length >= 24 else { return nil }
        return (Int64(bitPattern: priv), cid, refcnt)
    }

    static func size(of e: CacheEntry) -> Measure {
        if e.isTMSnapshots {
            return (0, 0, false, [])
        }
        var cutoff: Date? = nil
        if case .oldFiles(let days) = e.mode {
            cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        }
        var entryAcc = Accumulator()
        var denied = false
        var parts: [Part] = []
        for p in e.paths {
            let ta = Date()
            let r = dirAccum(p, cutoff, e.excluded)
            if CommandLine.arguments.contains("--timing"), Date().timeIntervalSince(ta) > 1 {
                FileHandle.standardError.write(String(format: "  SLOW %.2fs %@\n", Date().timeIntervalSince(ta), p.path).data(using: .utf8)!)
            }
            entryAcc.merge(r.acc)
            if r.denied { denied = true }
            parts.append((p, r.acc.reclaimable, r.acc.logicalTotal, r.denied))
        }
        return (entryAcc.reclaimable, entryAcc.logicalTotal, denied, parts)
    }

    static func sizeOf(_ url: URL, cutoff: Date? = nil, excluded: [String] = []) -> (size: Int64, logicalSize: Int64, denied: Bool) {
        let r = dirAccum(url, cutoff, excluded)
        return (r.acc.reclaimable, r.acc.logicalTotal, r.denied)
    }

    private static func dirAccum(_ url: URL, _ cutoff: Date?, _ excluded: [String] = []) -> (acc: Accumulator, denied: Bool) {
        var acc = Accumulator()
        if !excluded.isEmpty && excluded.contains(url.path) { return (acc, false) }
        let fm = FileManager.default
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { return (acc, false) }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return (acc, false) }
        if !isDir.boolValue {
            if let sz = fileAllocSize(url, cutoff) { acc.add(url: url, allocSize: sz) }
            return (acc, false)
        }
        if (try? fm.contentsOfDirectory(atPath: url.path)) == nil { return (acc, true) }
        var denied = false
        guard let en = fm.enumerator(at: url, includingPropertiesForKeys: keys, options: [],
                                     errorHandler: { _, _ in
                                         denied = true
                                         return true
                                     }) else { return (acc, true) }
        for case let u as URL in en {
            if !excluded.isEmpty && excluded.contains(u.path) { en.skipDescendants(); continue }
            if let sz = fileAllocSize(u, cutoff) { acc.add(url: u, allocSize: sz) }
        }
        return (acc, denied)
    }

    private static func fileAllocSize(_ u: URL, _ cutoff: Date?) -> Int64? {
        guard let v = try? u.resourceValues(forKeys: Set(keys)),
              v.isRegularFile == true, v.isSymbolicLink != true else { return nil }
        if let c = cutoff, let m = v.contentModificationDate, m > c { return nil }
        return Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
    }
}

enum Cleaner {
    /// 用户级路径安全白名单：只允许删除 ~/Library 深层路径、~/. 开头的点目录、用户临时目录及当前用户外接卷废纸篓
    static func isSafe(_ url: URL) -> Bool {
        let p = url.standardizedFileURL.path
        let home = NSHomeDirectory()
        if p.hasPrefix(home + "/") {
            let rest = String(p.dropFirst(home.count + 1))
            let comps = rest.split(separator: "/")
            if rest.hasPrefix("Library/") { return comps.count >= 3 }
            if rest.hasPrefix(".") { return comps.count >= 1 }
            return false
        }
        if p.hasPrefix("/var/folders/") || p.hasPrefix("/private/var/folders/") {
            return p.split(separator: "/").count >= 5
        }
        // /tmp 本身只用于"清空内容"（目录本身不会被删除），其下的任何子项都允许
        if p == "/private/tmp" || p == "/tmp" || p.hasPrefix("/private/tmp/") || p.hasPrefix("/tmp/") { return true }
        // 外接卷废纸篓：/Volumes/<vol>/.Trashes/<uid>(/...)
        if p.hasPrefix("/Volumes/") {
            let comps = p.split(separator: "/")
            if comps.count >= 4, comps[0] == "Volumes", comps[2] == ".Trashes", comps[3] == String(getuid()) {
                return true
            }
        }
        return false
    }

    /// 系统级路径安全白名单：只允许清理 /Library/Caches/*、/Library/Logs/*、/Library/Updates(/...)
    static func isSafeSystem(_ url: URL, allowRootContents: Bool = false) -> Bool {
        let p = url.standardizedFileURL.path
        if allowRootContents && p == "/Library/Updates" { return true }
        let comps = p.split(separator: "/")
        guard comps.count >= 3, comps[0] == "Library" else { return false }
        return comps[1] == "Caches" || comps[1] == "Logs" || comps[1] == "Updates"
    }

    /// 返回失败次数。条目被部分勾选时，递归清理任意层级被勾选的子项
    static func clean(_ e: CacheEntry) -> Int {
        guard e.deletable, !e.requiresAdmin else { return 1 }
        var failures = 0
        var cutoff: Date? = nil
        if case .oldFiles(let days) = e.mode {
            cutoff = Date().addingTimeInterval(-Double(days) * 86400)
        }
        if let items = e.items, !items.isEmpty, items.contains(where: { $0.checkState != .on }) {
            for it in items {
                failures += cleanItem(it, removeWhole: e.itemsAreChildren && cutoff == nil,
                                      cutoff: cutoff, excluded: e.excluded)
            }
        } else {
            for p in e.paths { failures += cleanPath(p, cutoff: cutoff, excluded: e.excluded) }
        }
        if e.postCleanAction == .resetQuickLook {
            runTool("/usr/bin/qlmanage", args: ["-r", "cache"])
        }
        return failures
    }

    private static func cleanItem(_ it: CacheItem, removeWhole: Bool, cutoff: Date?, excluded: [String]) -> Int {
        switch it.checkState {
        case .on:
            if removeWhole {
                return removeItem(it.url)
            } else {
                return cleanPath(it.url, cutoff: cutoff, excluded: excluded)
            }
        case .mixed:
            var f = 0
            for ch in it.children ?? [] {
                f += cleanItem(ch, removeWhole: cutoff == nil, cutoff: cutoff, excluded: excluded)
            }
            return f
        default:
            return 0
        }
    }

    private static func runTool(_ exe: String, args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        try? p.run()
        p.waitUntilExit()
    }

    /// 管理员提权批量清理：一次授权弹窗完成所有已勾选的系统级缓存与本地快照清理
    static func cleanPrivileged(_ targets: [CacheEntry]) -> (failures: Int, cancelled: Bool) {
        var contentsPaths: [String] = []
        var removePaths: [String] = []
        var thinTM = false
        var invalidCount = 0

        func collectItem(_ it: CacheItem, removeWhole: Bool) {
            switch it.checkState {
            case .on:
                if removeWhole {
                    if isSafeSystem(it.url, allowRootContents: false) { removePaths.append(it.url.standardizedFileURL.path) }
                    else { invalidCount += 1 }
                } else {
                    if isSafeSystem(it.url, allowRootContents: true) { contentsPaths.append(it.url.standardizedFileURL.path) }
                    else { invalidCount += 1 }
                }
            case .mixed:
                for ch in it.children ?? [] { collectItem(ch, removeWhole: true) }
            default:
                break
            }
        }

        for e in targets where e.deletable && e.requiresAdmin {
            if e.isTMSnapshots {
                thinTM = true
                continue
            }
            if let items = e.items, !items.isEmpty, items.contains(where: { $0.checkState != .on }) {
                for it in items { collectItem(it, removeWhole: e.itemsAreChildren) }
            } else {
                for p in e.paths {
                    if isSafeSystem(p, allowRootContents: true) { contentsPaths.append(p.standardizedFileURL.path) }
                    else { invalidCount += 1 }
                }
            }
        }

        func shQuote(_ s: String) -> String {
            return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }

        var cmds: [String] = ["fails=0"]
        for p in contentsPaths {
            let q = shQuote(p)
            cmds.append("if [ -d \(q) ] && [ ! -L \(q) ]; then /usr/bin/find \(q) -mindepth 1 -maxdepth 1 -exec /bin/rm -rf {} + 2>/dev/null || fails=$((fails+1)); elif [ -e \(q) ]; then /bin/rm -f -- \(q) 2>/dev/null || fails=$((fails+1)); fi")
        }
        for p in removePaths {
            let q = shQuote(p)
            cmds.append("if [ -e \(q) ] || [ -L \(q) ]; then /bin/rm -rf -- \(q) 2>/dev/null || fails=$((fails+1)); fi")
        }
        if thinTM {
            cmds.append("/usr/bin/tmutil thinlocalsnapshots / 9999999999 4 >/dev/null 2>&1 || fails=$((fails+1))")
        }
        cmds.append("echo $fails")

        if contentsPaths.isEmpty && removePaths.isEmpty && !thinTM {
            return (invalidCount, false)
        }

        let shellCmd = cmds.joined(separator: "; ")
        let escaped = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = "do shell script \"\(escaped)\" with administrator privileges"

        var errDict: NSDictionary?
        var outStr: String?
        let runScript = {
            if let script = NSAppleScript(source: source) {
                let res = script.executeAndReturnError(&errDict)
                outStr = res.stringValue
            }
        }
        if Thread.isMainThread { runScript() } else { DispatchQueue.main.sync(execute: runScript) }

        if let err = errDict {
            if let num = err[NSAppleScript.errorNumber] as? Int, num == -128 {
                return (0, true)
            }
            return (max(1, invalidCount + 1), false)
        }
        let scriptFails = Int((outStr ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        return (invalidCount + scriptFails, false)
    }

    static func removeItem(_ url: URL) -> Int {
        guard isSafe(url) else { return 1 }
        do { try FileManager.default.removeItem(at: url); return 0 } catch { return 1 }
    }

    /// 清空单个路径的内容（保留目录本身）
    static func cleanPath(_ p: URL, cutoff: Date?, excluded: [String] = []) -> Int {
        let fm = FileManager.default
        if excluded.contains(p.path) { return 0 }
        guard isSafe(p) else { return 1 }
        guard let rv = try? p.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]) else { return 0 }
        if rv.isSymbolicLink == true { return 0 }
        var failures = 0
        if rv.isDirectory == true {
            if let c = cutoff { return removeOld(in: p, cutoff: c, excluded: excluded) }
            guard let kids = try? fm.contentsOfDirectory(at: p, includingPropertiesForKeys: nil, options: []) else { return 1 }
            for k in kids where !excluded.contains(k.path) {
                do { try fm.removeItem(at: k) } catch { failures += 1 }
            }
        } else {
            if let c = cutoff, let m = (try? p.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, m > c { return 0 }
            do { try fm.removeItem(at: p) } catch { failures += 1 }
        }
        return failures
    }

    private static func removeOld(in dir: URL, cutoff: Date, excluded: [String] = []) -> Int {
        let fm = FileManager.default
        var failures = 0
        guard let en = fm.enumerator(at: dir,
                                     includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                                     options: [], errorHandler: { _, _ in true }) else { return 1 }
        var old: [URL] = []
        for case let u as URL in en {
            if !excluded.isEmpty && excluded.contains(u.path) { en.skipDescendants(); continue }
            guard let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  v.isRegularFile == true, let m = v.contentModificationDate, m < cutoff else { continue }
            old.append(u)
        }
        for u in old {
            do { try fm.removeItem(at: u) } catch { failures += 1 }
        }
        return failures
    }
}

// MARK: - 界面

final class ScanSession {
    var cancelled = false
    var done = 0
    var total = 0
}

/// 顶层「大类」节点（应用缓存、浏览器、开发工具……）
final class CategoryNode {
    let name: String
    var entries: [CacheEntry] = []
    var size: Int64 = 0
    init(name: String) { self.name = name }
}

let categorySymbols: [String: String] = [
    Cat.appCaches: "square.stack.3d.up",
    Cat.sandbox: "lock.shield",
    Cat.browser: "globe",
    Cat.state: "rectangle.on.rectangle",
    Cat.temp: "clock",
    Cat.device: "iphone",
    Cat.system: "gearshape.2",
    Cat.trash: "trash"
]

final class FileOutlineView: NSOutlineView {
    var onSpace: (() -> Void)?

    // 不显示展开箭头（单击条目任意位置即可展开 / 折叠）
    override func frameOfOutlineCell(atRow row: Int) -> NSRect { return .zero }

    // 单击条目任意位置展开 / 折叠；点中按钮（复选框、无权限）、按住修饰键多选、双击时不触发
    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let r = row(at: local)
        let plain = event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
        let onButton = hitTest(superview?.convert(event.locationInWindow, from: nil) ?? local) is NSButton
        super.mouseDown(with: event)
        guard r >= 0, plain, !onButton, event.clickCount == 1,
              let item = self.item(atRow: r), isExpandable(item) else { return }
        if isItemExpanded(item) { animator().collapseItem(item) } else { animator().expandItem(item) }
    }

    // 右键时若点击行不在选区内，先选中该行（与访达行为一致）
    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let r = row(at: p)
        if r >= 0 && !selectedRowIndexes.contains(r) {
            selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false)
        }
        return super.menu(for: event)
    }

    // 空格键：勾选 / 取消勾选所选行
    override func keyDown(with event: NSEvent) {
        let blocked: NSEvent.ModifierFlags = [.command, .option, .control]
        if event.charactersIgnoringModifiers == " " && event.modifierFlags.intersection(blocked).isEmpty {
            onSpace?()
        } else {
            super.keyDown(with: event)
        }
    }
}

// MARK: - 按钮样式
// 全部使用系统原生控件。用 macOS 26 SDK（Swift 6.2+）编译、并在 macOS 26 上运行时，
// 按钮是系统的玻璃胶囊，下拉菜单和搜索框由系统自动绘制成新样式；
// 旧 SDK / 旧系统自动回退为普通圆角样式。

func styleButton(_ b: NSButton, prominent: Bool, fontSize: CGFloat = 13) {
    b.font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
    #if compiler(>=6.2)
    if #available(macOS 26.0, *) {
        b.bezelStyle = .glass
        b.borderShape = .capsule
    } else {
        b.bezelStyle = .rounded
    }
    #else
    b.bezelStyle = .rounded
    #endif
    if prominent {
        // 系统强调色 + 白色文字
        b.bezelColor = NSColor.controlAccentColor
        b.attributedTitle = NSAttributedString(string: b.title, attributes: [
            .foregroundColor: NSColor.white,
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium)
        ])
    }
}

/// 是否已获得「完全磁盘访问权限」：尝试打开只有该权限才能读的 TCC 数据库
func hasFullDiskAccess() -> Bool {
    let probe = "/Library/Application Support/com.apple.TCC/TCC.db"
    let fd = open(probe, O_RDONLY)
    if fd >= 0 {
        close(fd)
        return true
    }
    if errno == ENOENT {
        // 找不到就换一个受保护的目录试
        let dir = NSHomeDirectory() + "/Library/Containers"
        return (try? FileManager.default.contentsOfDirectory(atPath: dir)) != nil
    }
    return false
}

/// 带圆角和描边的面板，用来装两个列表。
/// 圆角与窗口同心。窗口用的是苹果的“连续曲率”圆角（弧线从离角约 24pt 处就开始弯），
/// 面板必须用同样的曲线类型（.continuous），并且半径取同心值 4pt 的 1.5 倍（连续曲线的尾部更长），
/// 内外两条曲线才平行、角上空隙均匀。macOS 27+ 的同心值由系统按窗口实际圆角计算；旧系统固定 6pt。
/// 扁平表头：无立体渐变，小号半粗体次要色文字，底部一条细分隔线，保留排序箭头
final class FlatHeaderCell: NSTableHeaderCell {
    var sortKey = ""

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        NSColor.separatorColor.setFill()
        NSRect(x: cellFrame.minX, y: cellFrame.maxY - 1, width: cellFrame.width, height: 1).fill()   // 表头是 flipped 坐标
        // 列与列之间的竖分隔线（最后一列右侧不画）
        if let tv = (controlView as? NSTableHeaderView)?.tableView, let last = tv.tableColumns.last,
           last.headerCell !== self {
            let inset = cellFrame.height * 0.25
            NSRect(x: cellFrame.maxX - 1, y: cellFrame.minY + inset, width: 1, height: cellFrame.height - 2 * inset).fill()
        }
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let para = NSMutableParagraphStyle()
        para.alignment = alignment
        para.lineBreakMode = .byTruncatingTail
        let str = NSAttributedString(string: stringValue, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: para
        ])
        let sz = str.size()
        // 左右留白与行内文字对齐（数字列的右边缘与表头文字右边缘一致）
        let r = NSRect(x: cellFrame.minX + 8, y: cellFrame.minY + (cellFrame.height - sz.height) / 2,
                       width: cellFrame.width - 8 - 22, height: sz.height)   // 右侧留给排序箭头
        str.draw(in: r)

        // 排序箭头：画在列的右边缘
        guard let tv = (controlView as? NSTableHeaderView)?.tableView,
              let sd = tv.sortDescriptors.first, sd.key == sortKey else { return }
        let ax = cellFrame.maxX - 8 - 8          // 箭头靠列的右边缘
        let cy = cellFrame.midY
        let path = NSBezierPath()
        if sd.ascending {
            path.move(to: NSPoint(x: ax, y: cy + 2.5)); path.line(to: NSPoint(x: ax + 8, y: cy + 2.5)); path.line(to: NSPoint(x: ax + 4, y: cy - 2.5))
        } else {
            path.move(to: NSPoint(x: ax, y: cy - 2.5)); path.line(to: NSPoint(x: ax + 8, y: cy - 2.5)); path.line(to: NSPoint(x: ax + 4, y: cy + 2.5))
        }
        path.close()
        NSColor.secondaryLabelColor.setFill()
        path.fill()
    }
}

final class RoundedPane: NSView {
    var cornerRadiusDescription: String { return "\(layer?.cornerRadius ?? -1)" }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    #if compiler(>=6.4)
    @available(macOS 27.0, *)
    override var cornerConfiguration: NSViewCornerConfiguration? {
        return .corners(radius: .containerConcentric(0))      // 系统按窗口圆角算出同心半径
    }

    @available(macOS 27.0, *)
    override func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        if let e = effectiveCornerRadii {
            // 面板只有靠近窗口圆角的那个角有同心值，四个角统一用它，保持一致
            let r = max(e.topLeft, e.topRight, e.bottomLeft, e.bottomRight)
            layer?.cornerRadius = r > 0 ? r * 1.5 : 6
        }
    }
    #endif
}

/// 左侧大类列表的行：选中时画一块圆角高亮，四周留白一致
final class RoundedSelectionRowView: NSTableRowView {
    static let inset: CGFloat = 7        // 左右留白
    static let vInset: CGFloat = 2       // 上下留白（条目之间只留 4pt）

    override func drawSelection(in dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: RoundedSelectionRowView.inset, dy: RoundedSelectionRowView.vInset)
        let path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 12)
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        path.fill()
    }

    override var interiorBackgroundStyle: NSView.BackgroundStyle { return .normal }  // 选中时文字保持原色
}

final class MainController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate,
                            NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation {
    let window: NSWindow
    let outline = FileOutlineView()      // 右侧：子类详情
    let catTable = NSTableView()         // 左侧：大类列表
    let searchField = NSSearchField()
    let selectAllButton = NSButton(title: L10n.t("全不选", "Deselect All"), target: nil, action: nil)
    let scanButton = NSButton(title: L10n.t("重新扫描", "Rescan"), target: nil, action: nil)
    let spinner = NSProgressIndicator()
    let statusLabel = NSTextField(labelWithString: "")
    let permButton = NSButton(title: "", target: nil, action: nil)
    let cleanButton = NSButton(title: L10n.t("清理所选 ↩", "Clean Selected ↩"), target: nil, action: nil)

    private var all: [CacheEntry] = []
    private var cats: [CategoryNode] = []
    private var catNodes: [String: CategoryNode] = [:]
    private var warnings: [String] = []
    private var sortKey = "size"
    private var sortAscending = false
    private var session: ScanSession?
    private var scanning = false
    private var busy = false
    private var pending = 0                       // 超时后仍在后台计算的条目数
    private let pendingStack = NSStackView()      // 列表最下方的「扫描中…」提示
    private let pendingSpinner = NSProgressIndicator()
    private let pendingLabel = NSTextField(labelWithString: L10n.t("扫描中…", "Scanning…"))
    private let leftScroll = NSScrollView()
    private var refreshPending = false
    private var restoring = false
    private var hasFDA = false
    private var selectedCatName: String?
    private var ignoreCatSelection = false
    private var expandedItemPaths = Set<String>()        // 用户手动展开的一级子项（按路径记，条目重建后仍能恢复）
    private var expandedEntries = Set<ObjectIdentifier>()   // 默认全部折叠，只记录用户手动展开的
    private var iconCache: [String: NSImage] = [:]
    private let placeholderSpinner = NSProgressIndicator()
    private let placeholderLabel = NSTextField(labelWithString: L10n.t("正在扫描中…", "Scanning…"))
    private let placeholderStack = NSStackView()
    private var currentCat: CategoryNode? { return cats.first { $0.name == selectedCatName } }

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 700),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        buildUI()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }

    /// 调试用：把窗口内容渲染成 PNG（./VibeCleaner --snapshot 路径.png）
    func snapshot(to path: String) {
        for v in window.contentView?.subviews ?? [] where v is RoundedPane {
            print("pane \(v.frame) cornerRadius: \((v as? RoundedPane)?.cornerRadiusDescription ?? "-")")
        }
        if let f = window.contentView?.superview {
            print("frame view: \(f.frame) layer.cornerRadius=\(f.layer?.cornerRadius ?? -1) content=\(window.contentView!.frame) titlebar-safe-top=\(window.contentLayoutRect)")
        }
        guard let v = window.contentView?.superview ?? window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    // MARK: 构建界面

    @discardableResult
    private func addColumn(_ id: String, _ title: String, _ width: CGFloat, min: CGFloat = 50) -> NSTableColumn {
        let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        c.title = title
        let hc = FlatHeaderCell(textCell: title)
        hc.sortKey = id
        c.headerCell = hc
        c.width = width
        c.minWidth = min
        c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: id != "size")
        outline.addTableColumn(c)
        return c
    }

    @objc func appActivated() {
        // 用户可能刚去系统设置里授权：回到本应用时重新检测，状态变化就重新扫描
        if scanning || busy { return }
        if hasFullDiskAccess() != hasFDA { startScan() }
    }

    private func buildUI() {
        NotificationCenter.default.addObserver(self, selector: #selector(appActivated),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        window.title = "VibeCleaner"
        window.minSize = NSSize(width: 860, height: 420)
        window.isReleasedWhenClosed = false
        let frameName = "VibeCleanerMainWindow"
        if !window.setFrameUsingName(frameName) { window.center() }
        window.setFrameAutosaveName(frameName)

        // 窗口背景：浅色模式用非常浅的灰色，深色模式沿用系统窗口色
        window.backgroundColor = NSColor(name: nil) { ap in
            ap.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor.windowBackgroundColor : NSColor(white: 0.957, alpha: 1)
        }
        // 大纲表格
        outline.headerView = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: 30))
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.rowHeight = 34
        outline.style = .fullWidth          // 默认的 inset 样式会让表头和行左右各缩进约 10pt
        outline.indentationPerLevel = 0       // 不显示箭头；子项缩进由名称列自己处理
        outline.autoresizesOutlineColumn = false
        let nameCol = addColumn("name", L10n.t("名称", "Name"), 340, min: 160)
        let sizeCol = addColumn("size", L10n.t("大小", "Size"), 100, min: 70)
        let pathCol = addColumn("path", L10n.t("位置", "Location"), 420, min: 100)
        pathCol.maxWidth = 560                  // 位置列宽度上限
        // 只有「位置」列随窗口伸缩
        nameCol.resizingMask = .userResizingMask
        sizeCol.resizingMask = .userResizingMask
        pathCol.resizingMask = [.autoresizingMask, .userResizingMask]
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.outlineTableColumn = nameCol
        outline.sortDescriptors = [NSSortDescriptor(key: "size", ascending: false)]
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.onSpace = { [weak self] in self?.toggleSelectedRows() }

        // 右键菜单：在访达中显示 / 拷贝路径
        let menu = NSMenu()
        let m1 = NSMenuItem(title: L10n.t("在访达中显示", "Reveal in Finder"), action: #selector(revealSelected), keyEquivalent: "e")
        m1.keyEquivalentModifierMask = [.command]
        let m2 = NSMenuItem(title: L10n.t("拷贝路径", "Copy Path"), action: #selector(copyPaths), keyEquivalent: "")
        for m in [m1, m2] { m.target = self; menu.addItem(m) }
        outline.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.scrollerStyle = .overlay

        // 左侧：大类列表（行高更高）
        let catCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cat"))
        catCol.resizingMask = .autoresizingMask
        catTable.addTableColumn(catCol)
        catTable.headerView = nil
        catTable.rowHeight = 68
        catTable.style = .fullWidth
        catTable.intercellSpacing = NSSize(width: 0, height: 0)
        catTable.allowsEmptySelection = false
        catTable.allowsMultipleSelection = false
        catTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        catTable.dataSource = self
        catTable.delegate = self

        leftScroll.documentView = catTable
        leftScroll.hasVerticalScroller = true
        leftScroll.hasHorizontalScroller = false
        leftScroll.borderType = .noBorder
        leftScroll.scrollerStyle = .overlay
        leftScroll.automaticallyAdjustsContentInsets = false
        leftScroll.contentInsets = NSEdgeInsets(top: 5, left: 0, bottom: 5, right: 0)   // 首行上边距 = 5 + 2 = 7，与左右一致

        // 中间：过渡箭头

        // 顶部工具栏：全选/全不选 | 搜索
        selectAllButton.target = self
        selectAllButton.action = #selector(toggleSelectAll)
        selectAllButton.controlSize = .large
        styleButton(selectAllButton, prominent: false)
        selectAllButton.widthAnchor.constraint(equalToConstant: L10n.isChinese ? 88 : 112).isActive = true

        searchField.placeholderString = L10n.t("搜索名称 / 标识 / 路径", "Search name / identifier / path")
        searchField.sendsSearchStringImmediately = true
        searchField.target = self
        searchField.action = #selector(filterChanged)
        searchField.controlSize = .large

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setContentHuggingPriority(.required, for: .horizontal)

        scanButton.target = self
        scanButton.action = #selector(rescan)
        scanButton.controlSize = .large
        styleButton(scanButton, prominent: false, fontSize: 15)

        let topBar = NSView()
        for v in [selectAllButton, searchField] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            topBar.addSubview(v)
        }
        NSLayoutConstraint.activate([
            selectAllButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            selectAllButton.topAnchor.constraint(equalTo: topBar.topAnchor),
            selectAllButton.bottomAnchor.constraint(equalTo: topBar.bottomAnchor),
            searchField.leadingAnchor.constraint(equalTo: selectAllButton.trailingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),     // 搜索框占满剩余宽度
            searchField.centerYAnchor.constraint(equalTo: selectAllButton.centerYAnchor)
        ])

        // 底栏：已选 / 总容量 + 无权限按钮 + 清理
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.font = NSFont.systemFont(ofSize: 16, weight: .medium)
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        permButton.isBordered = false
        permButton.target = self
        permButton.action = #selector(openFDA)
        permButton.isHidden = true
        permButton.alignment = .left
        permButton.setContentHuggingPriority(.required, for: .horizontal)

        cleanButton.target = self
        cleanButton.action = #selector(cleanSelected)
        cleanButton.controlSize = .large
        styleButton(cleanButton, prominent: true, fontSize: 15)
        cleanButton.isEnabled = false

        let buttonRow = NSStackView(views: [scanButton, cleanButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 10
        buttonRow.distribution = .fillEqually
        buttonRow.alignment = .centerY
        for b in [scanButton, cleanButton] { b.heightAnchor.constraint(equalToConstant: 44).isActive = true }   // 按钮加高

        let infoStack = NSStackView(views: [statusLabel, permButton])
        infoStack.orientation = .vertical
        infoStack.alignment = .leading
        infoStack.spacing = 8

        let bottomBar = NSView()
        for v in [infoStack, buttonRow] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            bottomBar.addSubview(v)
        }
        let bm: CGFloat = 12
        NSLayoutConstraint.activate([
            infoStack.topAnchor.constraint(equalTo: bottomBar.topAnchor, constant: bm),
            infoStack.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: bm),
            infoStack.trailingAnchor.constraint(lessThanOrEqualTo: bottomBar.trailingAnchor, constant: -bm),
            buttonRow.topAnchor.constraint(equalTo: infoStack.bottomAnchor, constant: 12),
            buttonRow.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: bm),
            buttonRow.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -bm),
            buttonRow.bottomAnchor.constraint(equalTo: bottomBar.bottomAnchor, constant: -bm)
        ])

        // 左栏占位：扫描结果出来之前显示“正在扫描中”
        placeholderSpinner.style = .spinning
        placeholderSpinner.controlSize = .regular
        placeholderSpinner.isDisplayedWhenStopped = false
        placeholderLabel.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        placeholderLabel.textColor = .secondaryLabelColor
        placeholderStack.setViews([placeholderSpinner, placeholderLabel], in: .center)
        placeholderStack.orientation = .vertical
        placeholderStack.spacing = 12
        placeholderStack.alignment = .centerX

        guard let content = window.contentView else { return }
        let leftPane = RoundedPane(frame: .zero)
        let rightPane = RoundedPane(frame: .zero)
        let divider = NSBox()
        divider.boxType = .separator

        pendingSpinner.style = .spinning
        pendingSpinner.controlSize = .small
        pendingSpinner.isDisplayedWhenStopped = false
        pendingLabel.font = NSFont.systemFont(ofSize: 13)
        pendingLabel.textColor = .secondaryLabelColor
        pendingStack.setViews([pendingSpinner, pendingLabel], in: .center)
        pendingStack.orientation = .horizontal
        pendingStack.spacing = 6
        pendingStack.isHidden = true

        for v in [leftScroll, divider, bottomBar, placeholderStack, pendingStack] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            leftPane.addSubview(v)
        }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        rightPane.addSubview(scroll)
        for v in [topBar, leftPane, rightPane] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            topBar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            topBar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),

            // 左边栏：列表 + 内部底栏
            leftPane.topAnchor.constraint(equalTo: topBar.bottomAnchor, constant: 12),
            leftPane.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            leftPane.widthAnchor.constraint(equalToConstant: 285),
            leftPane.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),

            leftScroll.topAnchor.constraint(equalTo: leftPane.topAnchor),
            leftScroll.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor),
            leftScroll.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor),
            leftScroll.bottomAnchor.constraint(equalTo: divider.topAnchor),

            divider.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),
            divider.heightAnchor.constraint(equalToConstant: 1),

            bottomBar.leadingAnchor.constraint(equalTo: leftPane.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: leftPane.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: leftPane.bottomAnchor),

            pendingStack.centerXAnchor.constraint(equalTo: leftScroll.centerXAnchor),
            pendingStack.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -8),

            placeholderStack.centerXAnchor.constraint(equalTo: leftScroll.centerXAnchor),
            placeholderStack.centerYAnchor.constraint(equalTo: leftScroll.centerYAnchor),

            // 中间箭头

            // 右边栏：子类详情
            rightPane.topAnchor.constraint(equalTo: leftPane.topAnchor),
            rightPane.bottomAnchor.constraint(equalTo: leftPane.bottomAnchor),
            rightPane.leadingAnchor.constraint(equalTo: leftPane.trailingAnchor, constant: 12),   // 两栏间距 = 窗口边距
            rightPane.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),

            scroll.topAnchor.constraint(equalTo: rightPane.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: rightPane.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: rightPane.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: rightPane.trailingAnchor)
        ])
    }

    // MARK: 扫描

    @objc func rescan() { startScan() }

    func startScan() {
        hasFDA = hasFullDiskAccess()
        session?.cancelled = true
        let s = ScanSession()
        session = s
        all = []
        cats = []
        warnings = []
        expandedEntries.removeAll()
        expandedItemPaths.removeAll()
        scanning = true
        pending = 0
        updatePending()
        updatePlaceholder()
        catTable.reloadData()
        outline.reloadData()
        spinner.startAnimation(nil)
        scanButton.isEnabled = false
        updateStatus()

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let scanner = CacheScanner()
            let entries = scanner.collect()
            let warns = scanner.warnings
            DispatchQueue.main.async {
                guard let self = self, !s.cancelled else { return }
                s.total = entries.count
                self.warnings = warns
                self.updateStatus()
            }
            // 单个条目最多等 1.5 秒；超时的先不显示（它只是还在算，不是没权限），算完再补进列表，不拖住整个扫描
            var stragglers: [(CacheEntry, Future<SizeCalculator.Measure>)] = []
            let slock = NSLock()
            DispatchQueue.concurrentPerform(iterations: entries.count) { i in
                if s.cancelled { return }
                let e = entries[i]
                let fut = Future { SizeCalculator.size(of: e) }
                let r = fut.wait(1.5)
                if let r = r {
                    e.apply(size: r.size, logicalSize: r.logicalSize, denied: r.denied, parts: r.parts)
                } else {
                    slock.lock(); stragglers.append((e, fut)); slock.unlock()
                }
                DispatchQueue.main.async {
                    guard let self = self, !s.cancelled else { return }
                    s.done += 1
                    if r != nil && e.hasVisibleContent { self.all.append(e) }
                    self.scheduleRefresh()
                }
            }
            DispatchQueue.main.async {
                guard let self = self, !s.cancelled else { return }
                self.scanning = false
                self.pending = stragglers.count
                self.updatePending()
                self.spinner.stopAnimation(nil)
                self.scanButton.isEnabled = true
                self.applyFilter()
            }
            for (e, fut) in stragglers {
                DispatchQueue.global(qos: .utility).async {
                    let r = fut.wait(120)
                    DispatchQueue.main.async {
                        guard let self = self, !s.cancelled else { return }
                        self.pending = max(0, self.pending - 1)
                        self.updatePending()
                        guard let r = r else { return }
                        e.apply(size: r.size, logicalSize: r.logicalSize, denied: r.denied, parts: r.parts)
                        if e.hasVisibleContent { self.all.append(e) }
                        self.scheduleRefresh()
                    }
                }
            }
        }
    }

    private func scheduleRefresh() {
        if refreshPending { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self = self else { return }
            self.refreshPending = false
            self.applyFilter()
        }
    }

    // MARK: 过滤 / 排序 / 重建树

    @objc func filterChanged() { applyFilter() }

    private func updatePending() {
        let show = pending > 0 && !busy && !scanning
        pendingStack.isHidden = !show
        if show { pendingSpinner.startAnimation(nil) } else { pendingSpinner.stopAnimation(nil) }
    }

    private func updatePlaceholder() {
        let show = cats.isEmpty || busy
        placeholderStack.isHidden = !show
        leftScroll.isHidden = busy          // 清理中：列表让位给「正在清理中」
        if !show {
            placeholderSpinner.stopAnimation(nil)
            return
        }
        if busy {
            placeholderLabel.stringValue = L10n.t("正在清理中…", "Cleaning…")
            placeholderSpinner.startAnimation(nil)
        } else if scanning {
            placeholderLabel.stringValue = L10n.t("正在扫描中…", "Scanning…")
            placeholderSpinner.startAnimation(nil)
        } else {
            placeholderSpinner.stopAnimation(nil)
            placeholderLabel.stringValue = all.isEmpty ? L10n.t("没有发现可清理的缓存", "No cleanable caches found") : L10n.t("没有匹配的内容", "No matching items")
        }
    }

    private func entryLess(_ a: CacheEntry, _ b: CacheEntry) -> Bool {
        let c: ComparisonResult
        switch sortKey {
        case "name": c = a.name.localizedStandardCompare(b.name)
        case "ident": c = a.identifier.localizedStandardCompare(b.identifier)
        case "path": c = a.sortPath.localizedStandardCompare(b.sortPath)
        default: c = a.size == b.size ? .orderedSame : (a.size < b.size ? .orderedAscending : .orderedDescending)
        }
        if c == .orderedSame { return a.size > b.size }
        return sortAscending ? c == .orderedAscending : c == .orderedDescending
    }

    private func sortItems(_ e: CacheEntry) {
        guard var items = e.items else { return }
        let byName = (sortKey == "name")
        let asc = sortAscending
        let key = sortKey
        let less: (CacheItem, CacheItem) -> Bool = { a, b in
            if byName {
                let c = a.name.localizedStandardCompare(b.name)
                return asc ? c == .orderedAscending : c == .orderedDescending
            }
            if a.size == b.size {
                if a.logicalSize != b.logicalSize {
                    return (key == "size" && asc) ? a.logicalSize < b.logicalSize : a.logicalSize > b.logicalSize
                }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            return (key == "size" && asc) ? a.size < b.size : a.size > b.size
        }
        func sortRec(_ list: inout [CacheItem]) {
            list.sort(by: less)
            for it in list where it.children != nil {
                sortRec(&it.children!)
            }
        }
        sortRec(&items)
        e.items = items
    }

    func applyFilter() {
        let selectedObjs: [AnyObject] = outline.selectedRowIndexes.compactMap { r in
            outline.item(atRow: r).map { $0 as AnyObject }
        }

        let q = searchField.stringValue.trimmingCharacters(in: .whitespaces).lowercased()

        var groups: [String: [CacheEntry]] = [:]
        for e in all {
            if !q.isEmpty && !e.searchText.contains(q) { continue }
            groups[e.category, default: []].append(e)
        }

        var nodes: [CategoryNode] = []
        for (name, es) in groups {
            let node: CategoryNode
            if let n = catNodes[name] {
                node = n
            } else {
                node = CategoryNode(name: name)
                catNodes[name] = node
            }
            node.entries = es.sorted(by: entryLess)
            node.size = es.reduce(Int64(0)) { $0 + $1.size }
            for e in node.entries { sortItems(e) }
            nodes.append(node)
        }
        let asc = (sortKey == "size" && sortAscending)
        nodes.sort { asc ? $0.size < $1.size : $0.size > $1.size }
        cats = nodes
        if currentCat == nil { selectedCatName = cats.first?.name }

        ignoreCatSelection = true
        catTable.reloadData()
        if let i = cats.firstIndex(where: { $0.name == selectedCatName }) {
            catTable.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        }
        ignoreCatSelection = false

        outline.reloadData()
        restoreExpansion()

        var rows = IndexSet()
        for o in selectedObjs {
            let r = outline.row(forItem: o)
            if r >= 0 { rows.insert(r) }
        }
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        updateStatus()
        updatePlaceholder()
    }

    /// reloadData 会折叠所有行：默认全部折叠，只恢复用户手动展开过的
    private func restoreExpansion() {
        restoring = true
        if let c = currentCat {
            for e in c.entries where e.expandable && expandedEntries.contains(ObjectIdentifier(e)) {
                outline.expandItem(e)
                reexpandItems(of: e)
            }
        }
        restoring = false
    }

    /// 条目展开后，递归把用户之前展开过的各级子项也展开回来
    private func reexpandItems(of e: CacheEntry) {
        reexpandChildren(e.items ?? [])
    }

    private func reexpandChildren(_ items: [CacheItem]) {
        for it in items where it.expandable && expandedItemPaths.contains(it.url.path) {
            if !outline.isItemExpanded(it) { outline.expandItem(it) }
            if let ch = it.children { reexpandChildren(ch) }
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !restoring else { return }
        let obj = notification.userInfo?["NSObject"]
        if let e = obj as? CacheEntry { expandedEntries.insert(ObjectIdentifier(e)) }
        else if let it = obj as? CacheItem { expandedItemPaths.insert(it.url.path) }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !restoring else { return }
        let obj = notification.userInfo?["NSObject"]
        if let e = obj as? CacheEntry { expandedEntries.remove(ObjectIdentifier(e)) }
        else if let it = obj as? CacheItem { expandedItemPaths.remove(it.url.path) }
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        if let d = outlineView.sortDescriptors.first, let k = d.key {
            sortKey = k
            sortAscending = d.ascending
            applyFilter()
        }
    }

    // MARK: 状态栏

    private func checkedEntries() -> [CacheEntry] {
        return cats.flatMap { $0.entries }.filter { $0.deletable && $0.checkState != .off }
    }

    private func permTitle(_ text: String, underline: Bool = true) -> NSAttributedString {
        var attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.systemRed,
            .font: NSFont.systemFont(ofSize: 13)
        ]
        if underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        return NSAttributedString(string: text, attributes: attrs)
    }

    private func updateStatus() {
        let entries = cats.flatMap { $0.entries }
        let deletable = entries.filter { $0.deletable }
        let total = deletable.reduce(Int64(0)) { $0 + $1.size }
        let checked = deletable.filter { $0.checkState != .off }
        let checkedTotal = checked.reduce(Int64(0)) { $0 + $1.selectedSize }
        // 左栏还是空的时候，占位符已经在显示“正在扫描中”，底栏不再重复
        let showScanning = scanning && !cats.isEmpty
        statusLabel.stringValue = L10n.t("已选 \(formatSize(checkedTotal)) / \(formatSize(total))", "Selected \(formatSize(checkedTotal)) / \(formatSize(total))") + (showScanning ? L10n.t(" · 扫描中…", " · Scanning…") : "")
        statusLabel.textColor = scanning ? .secondaryLabelColor : .labelColor   // 扫描中统计还在变，用灰色

        let denied = all.filter { $0.restricted }.count + warnings.count
        permButton.isHidden = hasFDA || denied == 0
        if denied > 0 { permButton.attributedTitle = permTitle(L10n.t("⚠︎ \(denied) 处无权限", "⚠︎ \(denied) restricted"), underline: false) }

        let anyOn = checked.contains { $0.checkState != .off }
        selectAllButton.title = anyOn ? L10n.t("全不选", "Deselect All") : L10n.t("全选", "Select All")
        selectAllButton.isEnabled = !deletable.isEmpty
        cleanButton.isEnabled = !checked.isEmpty && !busy
    }

    // MARK: 数据源

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item = item else { return currentCat?.entries.count ?? 0 }
        if let e = item as? CacheEntry {
            if e.items == nil && e.expandable { loadItems(e) }
            return e.items?.count ?? 0
        }
        if let it = item as? CacheItem {
            if it.children == nil && it.expandable { loadChildren(it) }
            return it.children?.count ?? 0
        }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item = item else {
            if let c = currentCat, index < c.entries.count { return c.entries[index] }
            return NSNull()
        }
        if let e = item as? CacheEntry, let items = e.items { return items[index] }
        if let it = item as? CacheItem, let ch = it.children { return ch[index] }
        return NSNull()
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if let e = item as? CacheEntry { return e.expandable }
        if let it = item as? CacheItem { return it.expandable }
        return false
    }

    /// 任意层级子项展开：列出它的直接子项，并在后台计算每个子项的 APFS 去重体积
    private func loadChildren(_ parent: CacheItem) {
        guard let e = parent.entry else { parent.children = []; return }
        let kids = ((try? FileManager.default.contentsOfDirectory(
            at: parent.url, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? [])
            .filter { !e.excluded.contains($0.path) }
        let nextDepth = parent.depth + 1
        let created: [CacheItem] = kids.map { u in
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            let it = CacheItem(url: u, name: u.lastPathComponent, size: -1, selected: parent.selected, entry: e)
            it.isDir = isDir
            it.depth = nextDepth
            it.parent = parent
            return it
        }
        parent.children = created
        sortItems(e)
        let excluded = e.excluded
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            DispatchQueue.concurrentPerform(iterations: created.count) { i in
                let r = SizeCalculator.sizeOf(created[i].url, excluded: excluded)
                created[i].size = r.size
                created[i].logicalSize = r.logicalSize
                created[i].restricted = r.denied
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                parent.children = created.filter { $0.size > 0 || $0.logicalSize > 0 || $0.restricted }
                self.sortItems(e)
                if self.outline.row(forItem: parent) >= 0 {
                    self.outline.reloadItem(parent, reloadChildren: true)
                    self.restoring = true
                    if self.expandedItemPaths.contains(parent.url.path) && !self.outline.isItemExpanded(parent) {
                        self.outline.expandItem(parent)
                    }
                    self.reexpandChildren(parent.children ?? [])
                    self.restoring = false
                    self.reloadChecks()
                }
            }
        }
    }

    /// 单路径条目：展开时列出其直接子项，并在后台计算每个子项的 APFS 去重体积
    private func loadItems(_ e: CacheEntry) {
        guard e.paths.count == 1 else { e.items = []; return }
        let dir = e.paths[0]
        let kids = ((try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? [])
            .filter { !e.excluded.contains($0.path) }
        e.itemsAreChildren = true
        let created: [CacheItem] = kids.map { u in
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            let it = CacheItem(url: u, name: u.lastPathComponent, size: -1, selected: e.selected, entry: e)
            it.isDir = isDir
            return it
        }
        e.items = created
        sortItems(e)

        var cutoff: Date? = nil
        if case .oldFiles(let days) = e.mode { cutoff = Date().addingTimeInterval(-Double(days) * 86400) }
        let cutoffDate = cutoff
        let excluded = e.excluded
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            DispatchQueue.concurrentPerform(iterations: created.count) { i in
                let r = SizeCalculator.sizeOf(created[i].url, cutoff: cutoffDate, excluded: excluded)
                created[i].size = r.size
                created[i].logicalSize = r.logicalSize
                created[i].restricted = r.denied
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                e.items = created.filter { $0.size > 0 || $0.logicalSize > 0 || $0.restricted }
                self.sortItems(e)
                if self.outline.row(forItem: e) >= 0 {
                    self.outline.reloadItem(e, reloadChildren: true)
                    if self.expandedEntries.contains(ObjectIdentifier(e)) && !self.outline.isItemExpanded(e) {
                        self.restoring = true
                        self.outline.expandItem(e)
                        self.restoring = false
                    }
                    self.restoring = true
                    self.reexpandItems(of: e)
                    self.restoring = false
                }
                self.updateStatus()
            }
        }
    }

    // MARK: 单元格

    private func symbolImage(_ name: String) -> NSImage {
        let key = "sym:" + name
        if let c = iconCache[key] { return c }
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(named: NSImage.folderName) ?? NSImage()
        iconCache[key] = img
        return img
    }

    private func icon(for e: CacheEntry) -> NSImage {
        if let u = e.appURL {
            if let c = iconCache[u.path] { return c }
            let img = NSWorkspace.shared.icon(forFile: u.path)
            iconCache[u.path] = img
            return img
        }
        return symbolImage(e.symbol ?? "folder")
    }

    private func textCell(_ idStr: String, _ text: String, align: NSTextAlignment = .left,
                          color: NSColor = .labelColor, mono: Bool = false, bold: Bool = false, tooltip: String? = nil, size: CGFloat = 13) -> NSView {
        let id = NSUserInterfaceItemIdentifier(idStr)
        let cell: NSTableCellView
        if let c = outline.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = c
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.translatesAutoresizingMaskIntoConstraints = false
            tf.lineBreakMode = .byTruncatingTail
            cell.addSubview(tf)
            cell.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        cell.textField?.stringValue = text
        cell.textField?.alignment = align
        cell.textField?.textColor = color
        let w: NSFont.Weight = bold ? .medium : .regular
        cell.textField?.font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: w)
                                    : NSFont.systemFont(ofSize: size, weight: w)
        cell.toolTip = tooltip
        return cell
    }

    private func buildNameCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let cb = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleCheck(_:)))
        cb.allowsMixedState = true
        cb.translatesAutoresizingMaskIntoConstraints = false
        let iv = NSImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.imageScaling = .scaleProportionallyUpOrDown
        let tf = NSTextField(labelWithString: "")
        tf.translatesAutoresizingMaskIntoConstraints = false
        tf.lineBreakMode = .byTruncatingTail
        cell.addSubview(cb)
        cell.addSubview(iv)
        cell.addSubview(tf)
        cell.imageView = iv
        cell.textField = tf
        NSLayoutConstraint.activate([
            cb.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            cb.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            cb.widthAnchor.constraint(equalToConstant: 18),
            iv.leadingAnchor.constraint(equalTo: cb.trailingAnchor, constant: 4),
            iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 20),
            iv.heightAnchor.constraint(equalToConstant: 20),
            tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 6),
            tf.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -8),
            tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    /// 未勾选（不会被清理）的条目整行变灰
    private func isDimmed(_ item: Any) -> Bool {
        return false          // 不选中的条目也保持正常颜色，不再变灰
    }

    private func nameCell(_ item: Any) -> NSView {
        let id = NSUserInterfaceItemIdentifier("nameCell")
        let cell = (outline.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? buildNameCell(id)
        guard let cb = cell.subviews.compactMap({ $0 as? NSButton }).first else { return cell }
        cell.imageView?.contentTintColor = nil
        cell.toolTip = nil
        cb.toolTip = nil
        cell.textField?.font = NSFont.systemFont(ofSize: 13)
        // 子项缩进（不显示展开箭头，缩进自己处理；深层级用 18pt 步长）
        let depth = (item as? CacheItem)?.depth ?? 0
        let indent: CGFloat = 2 + 18 * CGFloat(min(depth, 8))
        if let lead = cell.constraints.first(where: { ($0.firstItem as? NSButton) === cb && $0.firstAttribute == .leading }) {
            lead.constant = indent
        }
        let dim = isDimmed(item)
        cell.textField?.textColor = dim ? .tertiaryLabelColor : .labelColor
        cell.imageView?.alphaValue = dim ? 0.4 : 1.0

        if let e = item as? CacheEntry {
            cell.textField?.stringValue = e.name
            cell.textField?.font = NSFont.systemFont(ofSize: 14, weight: .medium)
            cell.imageView?.image = icon(for: e)
            if e.appURL == nil && e.symbol != nil { cell.imageView?.contentTintColor = .secondaryLabelColor }
            var tips = [e.identifier]
            if e.requiresAdmin { tips.append(L10n.t("清理此项需要管理员权限", "Requires administrator privileges to clean")) }
            if !e.deletable { tips.append(L10n.t("仅报告体积，不支持直接删除（双击可在访达中打开）", "Read-only report (double-click to reveal in Finder)")) }
            if e.isTMSnapshots && !e.snapshotNames.isEmpty { tips.append(e.snapshotNames.joined(separator: "\n")) }
            cell.toolTip = tips.joined(separator: "\n")
            cb.isEnabled = e.deletable
            cb.state = e.checkState
        } else if let it = item as? CacheItem {
            cell.textField?.stringValue = it.name
            cell.imageView?.image = symbolImage(it.isDir ? "folder" : "doc")
            cell.imageView?.contentTintColor = .secondaryLabelColor
            cell.toolTip = it.url.path
            cb.isEnabled = it.entry?.deletable ?? false
            cb.state = it.checkState
        }
        return cell
    }

    // MARK: 左侧大类列表

    func numberOfRows(in tableView: NSTableView) -> Int {
        return tableView === catTable ? cats.count : 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard tableView === catTable, row >= 0, row < cats.count else { return nil }
        return catCell(cats[row])
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !ignoreCatSelection, let tv = notification.object as? NSTableView, tv === catTable else { return }
        let row = catTable.selectedRow
        guard row >= 0, row < cats.count else { return }
        selectedCatName = cats[row].name
        outline.reloadData()
        restoreExpansion()
        if outline.numberOfRows > 0 { outline.scrollRowToVisible(0) }
        updateStatus()
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard tableView === catTable else { return nil }
        return RoundedSelectionRowView(frame: .zero)
    }

    private func buildCatCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let cb = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleCatCheck(_:)))
        cb.allowsMixedState = true
        cb.translatesAutoresizingMaskIntoConstraints = false
        let iv = NSImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.imageScaling = .scaleProportionallyUpOrDown
        let tf = NSTextField(labelWithString: "")
        tf.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        tf.lineBreakMode = .byTruncatingTail
        let sub = NSTextField(labelWithString: "")
        sub.font = NSFont.systemFont(ofSize: 13)
        sub.textColor = .secondaryLabelColor
        sub.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [tf, sub])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(cb)
        cell.addSubview(iv)
        cell.addSubview(stack)
        cell.imageView = iv
        cell.textField = tf
        NSLayoutConstraint.activate([
            cb.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 20),
            cb.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            cb.widthAnchor.constraint(equalToConstant: 18),
            iv.leadingAnchor.constraint(equalTo: cb.trailingAnchor, constant: 8),
            iv.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            iv.widthAnchor.constraint(equalToConstant: 28),
            iv.heightAnchor.constraint(equalToConstant: 28),
            stack.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 10),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -20),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    private func catCell(_ c: CategoryNode) -> NSView {
        let id = NSUserInterfaceItemIdentifier("catCell")
        let cell = (catTable.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? buildCatCell(id)
        var dim = false
        if let cb = cell.subviews.compactMap({ $0 as? NSButton }).first {
            cb.isEnabled = c.entries.contains { $0.deletable }
            cb.state = checkState(of: c)
            dim = false          // 不再变灰
        }
        if let stack = cell.subviews.compactMap({ $0 as? NSStackView }).first,
           let sub = stack.arrangedSubviews.last as? NSTextField {
            sub.stringValue = L10n.t("\(c.entries.count) 项 · \(formatSize(c.size))", "\(c.entries.count) \(c.entries.count == 1 ? "item" : "items") · \(formatSize(c.size))")
            sub.textColor = dim ? .tertiaryLabelColor : .secondaryLabelColor
        }
        cell.textField?.textColor = dim ? .tertiaryLabelColor : .labelColor
        cell.imageView?.alphaValue = dim ? 0.4 : 1.0
        cell.textField?.stringValue = c.name
        cell.imageView?.image = symbolImage(categorySymbols[c.name] ?? "folder")
        cell.imageView?.contentTintColor = .secondaryLabelColor
        return cell
    }

    @objc func toggleCatCheck(_ sender: NSButton) {
        let row = catTable.row(for: sender)
        guard row >= 0, row < cats.count else { return }
        if busy { reloadChecks(); return }
        let c = cats[row]
        let newOn = (checkState(of: c) != .on)
        for e in c.entries where e.deletable { e.setChecked(newOn) }
        reloadChecks()
    }

    private func permCell() -> NSView {
        let id = NSUserInterfaceItemIdentifier("permCell")
        if let c = outline.makeView(withIdentifier: id, owner: self) as? NSTableCellView { return c }
        let cell = NSTableCellView()
        cell.identifier = id
        let b = NSButton(title: "", target: self, action: #selector(openFDA))
        b.isBordered = false
        b.attributedTitle = permTitle(L10n.t("无权限", "No Access"))
        b.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(b)
        NSLayoutConstraint.activate([
            b.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            b.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let col = tableColumn else { return nil }
        switch col.identifier.rawValue {
        case "name":
            return nameCell(item)
        case "size":
            if let e = item as? CacheEntry {
                if e.isTMSnapshots {
                    let txt = L10n.t("\(e.snapshotCount) 个快照", "\(e.snapshotCount) snapshots")
                    return textCell("sizeCell", txt, align: .right, color: .labelColor, mono: true, bold: true,
                                    tooltip: e.snapshotNames.joined(separator: "\n"), size: 13)
                }
                if e.restricted && e.size == 0 && e.logicalSize == 0 && !hasFDA { return permCell() }
                let tip = cloneTooltip(reclaimable: e.size, logical: e.logicalSize)
                return textCell("sizeCell", formatSize(e.size), align: .right,
                                color: isDimmed(e) ? .tertiaryLabelColor : .labelColor, mono: true, bold: true,
                                tooltip: tip, size: 14)
            }
            if let it = item as? CacheItem {
                if it.size < 0 { return textCell("sizeCell", L10n.t("计算中…", "Calculating…"), align: .right, color: .secondaryLabelColor) }
                if it.restricted && it.size == 0 && it.logicalSize == 0 && !hasFDA { return permCell() }
                let tip = cloneTooltip(reclaimable: it.size, logical: it.logicalSize)
                return textCell("sizeCell", formatSize(it.size), align: .right,
                                color: isDimmed(it) ? .tertiaryLabelColor : .labelColor, mono: true, tooltip: tip)
            }
            return textCell("sizeCell", "")
        default:
            if let e = item as? CacheEntry {
                var tips: [String] = e.isTMSnapshots ? e.snapshotNames : e.paths.map { $0.path }
                if let ct = cloneTooltip(reclaimable: e.size, logical: e.logicalSize) { tips.append(ct) }
                return textCell("pathCell", e.locationText,
                                color: isDimmed(e) ? .tertiaryLabelColor : .secondaryLabelColor, bold: true,
                                tooltip: tips.joined(separator: "\n"), size: 13)
            }
            if let it = item as? CacheItem {
                var loc = shortPath(it.url.path)
                if let note = cloneNote(reclaimable: it.size, logical: it.logicalSize) { loc += " · " + note }
                var tip = it.url.path
                if let ct = cloneTooltip(reclaimable: it.size, logical: it.logicalSize) { tip += "\n" + ct }
                return textCell("pathCell", loc,
                                color: isDimmed(it) ? .tertiaryLabelColor : .secondaryLabelColor, tooltip: tip)
            }
            return textCell("pathCell", "")
        }
    }

    // MARK: 勾选

    private func checkState(of node: Any) -> NSControl.StateValue {
        if let c = node as? CategoryNode {
            let es = c.entries.filter { $0.deletable }
            if es.isEmpty { return .off }
            let states = es.map { $0.checkState }
            if states.allSatisfy({ $0 == .on }) { return .on }
            if states.allSatisfy({ $0 == .off }) { return .off }
            return .mixed
        }
        if let e = node as? CacheEntry { return e.checkState }
        if let i = node as? CacheItem { return i.checkState }
        return .off
    }

    private func setChecked(_ node: Any, _ on: Bool) {
        if let c = node as? CategoryNode {
            for e in c.entries where e.deletable { e.setChecked(on) }
        } else if let e = node as? CacheEntry {
            if e.deletable { e.setChecked(on) }
        } else if let i = node as? CacheItem {
            if let e = i.entry, e.deletable {
                i.setAll(on)
                i.syncAncestors()
            }
        }
    }

    @objc func toggleCheck(_ sender: NSButton) {
        let row = outline.row(for: sender)
        guard row >= 0, let node = outline.item(atRow: row) else { return }
        if busy { reloadChecks(); return }
        let newOn = (checkState(of: node) != .on)
        var nodes: [Any] = [node]
        if outline.selectedRowIndexes.contains(row) {
            nodes = outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) }
        }
        for n in nodes { setChecked(n, newOn) }
        reloadChecks()
    }

    @objc func toggleSelectAll() {
        if busy { return }
        let entries = cats.flatMap { $0.entries }.filter { $0.deletable }
        guard !entries.isEmpty else { return }
        let newOn = !entries.contains { $0.checkState != .off }   // 有选中的 → 全不选；一个都没选 → 全选
        for e in entries { e.setChecked(newOn) }
        reloadChecks()
    }

    private func toggleSelectedRows() {
        if busy { return }
        let nodes = selectedNodes()
        guard !nodes.isEmpty else { return }
        let newOn = !nodes.allSatisfy { checkState(of: $0) == .on }
        for n in nodes { setChecked(n, newOn) }
        reloadChecks()
    }

    private func reloadChecks() {
        if !cats.isEmpty {
            ignoreCatSelection = true
            catTable.reloadData(forRowIndexes: IndexSet(integersIn: 0..<cats.count), columnIndexes: IndexSet(integer: 0))
            ignoreCatSelection = false
        }
        let n = outline.numberOfRows
        if n > 0 {
            outline.reloadData(forRowIndexes: IndexSet(integersIn: 0..<n),
                               columnIndexes: IndexSet(integersIn: 0..<outline.numberOfColumns))
        }
        updateStatus()
    }

    // MARK: 访达 / 复制

    private func selectedNodes() -> [Any] {
        return outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) }
    }

    private func revealURLs(_ nodes: [Any]) -> [URL] {
        let fm = FileManager.default
        var urls: [URL] = []
        for n in nodes {
            if let e = n as? CacheEntry {
                let u = e.paths.count > 1 ? e.revealURL : (e.paths.first ?? e.revealURL)
                if fm.fileExists(atPath: u.path) { urls.append(u) }
            } else if let i = n as? CacheItem {
                if fm.fileExists(atPath: i.url.path) { urls.append(i.url) }
            }
        }
        return urls
    }

    @objc func revealSelected() {
        var urls = revealURLs(selectedNodes())
        if urls.isEmpty { NSSound.beep(); return }
        if urls.count > 12 { urls = Array(urls.prefix(12)) }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc func doubleClicked() {
        let row = outline.clickedRow
        guard row >= 0, let node = outline.item(atRow: row) else { return }
        let urls = revealURLs([node])
        if urls.isEmpty { NSSound.beep(); return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc func copyPaths() {
        var lines: [String] = []
        for n in selectedNodes() {
            if let e = n as? CacheEntry { lines += e.paths.map { $0.path } }
            else if let i = n as? CacheItem { lines.append(i.url.path) }
        }
        guard !lines.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    @objc func openFDA() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let a = menuItem.action else { return true }
        if a == #selector(revealSelected) || a == #selector(copyPaths) {
            return !revealURLs(selectedNodes()).isEmpty
        }
        if a == #selector(cleanSelected) { return !busy && !checkedEntries().isEmpty }
        if a == #selector(rescan) { return !scanning && !busy }
        return true
    }

    // MARK: 清理

    @objc func cleanSelected() {
        let targets = checkedEntries()
        guard !targets.isEmpty, !busy else { NSSound.beep(); return }
        performClean(targets)
    }

    private var toastView: NSView?
    private var toastToken = 0

    /// 窗口底部居中的浮动提示，几秒后自动淡出
    private func showToast(_ text: String, warning: Bool) {
        guard let content = window.contentView else { return }
        toastView?.removeFromSuperview()
        toastToken += 1
        let token = toastToken

        let label = NSTextField(wrappingLabelWithString: text)
        label.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = (warning ? NSColor.systemOrange : NSColor.black.withAlphaComponent(0.82)).cgColor
        box.layer?.cornerRadius = 18
        box.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        content.addSubview(box)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -10),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -20),
            box.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            box.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -28),
            box.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -80)
        ])
        toastView = box
        box.alphaValue = 0
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; box.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + (warning ? 7 : 3.5)) { [weak self, weak box] in
            guard let self = self, self.toastToken == token, let box = box else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.4; box.animator().alphaValue = 0 },
                                                 completionHandler: { box.removeFromSuperview() })
        }
    }

    private func performClean(_ targets: [CacheEntry]) {
        busy = true
        spinner.startAnimation(nil)
        scanButton.isEnabled = false
        cleanButton.isEnabled = false
        updatePlaceholder()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var freed: Int64 = 0
            var failures = 0
            var adminCancelled = false
            var cleanedCount = 0
            var results: [(CacheEntry, SizeCalculator.Measure, [String]?)] = []

            let userTargets = targets.filter { !$0.requiresAdmin }
            let adminTargets = targets.filter { $0.requiresAdmin }

            for e in userTargets {
                let before = e.size
                failures += Cleaner.clean(e)
                let r = SizeCalculator.size(of: e)
                freed += max(0, before - r.size)
                cleanedCount += 1
                results.append((e, r, nil))
            }

            if !adminTargets.isEmpty {
                let privRes = Cleaner.cleanPrivileged(adminTargets)
                adminCancelled = privRes.cancelled
                failures += privRes.failures
                if !adminCancelled {
                    for e in adminTargets {
                        let before = e.size
                        let snaps: [String]? = e.isTMSnapshots ? CacheScanner.listLocalSnapshots() : nil
                        let r = SizeCalculator.size(of: e)
                        freed += max(0, before - r.size)
                        cleanedCount += 1
                        results.append((e, r, snaps))
                    }
                }
            }

            DispatchQueue.main.async {
                guard let self = self else { return }
                for (e, r, snaps) in results {
                    e.selected = false          // 清理完回到全不选
                    if let snaps = snaps { e.snapshotNames = snaps }
                    e.apply(size: r.size, logicalSize: r.logicalSize, denied: r.denied, parts: r.parts)
                }
                self.all.removeAll { !$0.hasVisibleContent }
                self.busy = false
                self.spinner.stopAnimation(nil)
                self.updatePlaceholder()
                self.scanButton.isEnabled = !self.scanning
                self.applyFilter()

                if adminCancelled && userTargets.isEmpty {
                    self.showToast(L10n.t("已取消管理员授权，系统级项目未清理", "Administrator authorization cancelled; system items were not cleaned"), warning: true)
                } else if adminCancelled {
                    self.showToast(L10n.t("已清理 \(cleanedCount) 项用户缓存，释放约 \(formatSize(freed))；已取消管理员授权，系统级项目未清理", "Cleaned \(cleanedCount) user item(s), freed ~\(formatSize(freed)); admin auth cancelled for system items"), warning: true)
                } else if failures > 0 {
                    self.showToast(L10n.t("已清理 \(cleanedCount) 项，释放约 \(formatSize(freed))；有 \(failures) 个文件未能删除（可能被占用或缺少完全磁盘访问权限）", "Cleaned \(cleanedCount) items, freed ~\(formatSize(freed)); \(failures) file(s) could not be deleted (in use or Full Disk Access required)"), warning: true)
                } else {
                    self.showToast(L10n.t("清理完成，已清理 \(cleanedCount) 项，释放约 \(formatSize(freed))", "Done. Cleaned \(cleanedCount) items, freed ~\(formatSize(freed))"), warning: false)
                }
            }
        }
    }
}

// MARK: - 应用入口

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: MainController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let c = MainController()
        controller = c
        buildMenu(c)
        c.show()
        NSApp.activate(ignoringOtherApps: true)
        c.startScan()
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            let path = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                c.snapshot(to: path)
                NSApp.terminate(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { return true }

    private func buildMenu(_ c: MainController) {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L10n.t("关于 VibeCleaner", "About VibeCleaner"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: L10n.t("隐藏 VibeCleaner", "Hide VibeCleaner"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: L10n.t("关闭窗口并退出", "Close Window & Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: L10n.t("退出 VibeCleaner", "Quit VibeCleaner"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        func make(_ title: String, _ sel: Selector, _ key: String) -> NSMenuItem {
            let m = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            m.keyEquivalentModifierMask = key.isEmpty ? [] : [.command]
            m.target = c
            return m
        }

        let actionItem = NSMenuItem()
        mainMenu.addItem(actionItem)
        let actionMenu = NSMenu(title: L10n.t("操作", "Actions"))
        actionMenu.addItem(make(L10n.t("重新扫描", "Rescan"), #selector(MainController.rescan), "r"))
        actionMenu.addItem(make(L10n.t("在访达中显示", "Reveal in Finder"), #selector(MainController.revealSelected), "e"))
        let cleanItem = make(L10n.t("清理所选", "Clean Selected"), #selector(MainController.cleanSelected), "\r")
        cleanItem.keyEquivalentModifierMask = []
        actionMenu.addItem(cleanItem)
        actionMenu.addItem(NSMenuItem.separator())
        actionMenu.addItem(make(L10n.t("打开完全磁盘访问权限设置…", "Open Full Disk Access Settings…"), #selector(MainController.openFDA), ""))
        actionItem.submenu = actionMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: L10n.t("编辑", "Edit"))
        editMenu.addItem(withTitle: L10n.t("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L10n.t("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L10n.t("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L10n.t("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }
}

// 只读命令行模式：./VibeCleaner --dump  扫描并打印结果后退出（不删除任何东西）
if CommandLine.arguments.contains("--dump") {
    let scanner = CacheScanner()
    let t0 = Date()
    let entries = scanner.collect()
    let t1 = Date()
    var measures = [SizeCalculator.Measure?](repeating: nil, count: entries.count)
    var costs = [Double](repeating: 0, count: entries.count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: entries.count) { i in
        let a = Date()
        let r = SizeCalculator.size(of: entries[i])
        let c = Date().timeIntervalSince(a)
        lock.lock(); measures[i] = r; costs[i] = c; lock.unlock()
    }
    if CommandLine.arguments.contains("--timing") {
        FileHandle.standardError.write(String(format: "collect %.2fs, size %.2fs, entries %d\n",
            t1.timeIntervalSince(t0), Date().timeIntervalSince(t1), entries.count).data(using: .utf8)!)
        for i in costs.indices.sorted(by: { costs[$0] > costs[$1] }).prefix(8) {
            FileHandle.standardError.write(String(format: "  %.2fs  %@\n", costs[i], entries[i].name).data(using: .utf8)!)
        }
    }
    for (i, e) in entries.enumerated() {
        if let r = measures[i] { e.apply(size: r.size, logicalSize: r.logicalSize, denied: r.denied, parts: r.parts) }
    }
    for e in entries.sorted(by: { $0.size > $1.size }) where e.hasVisibleContent {
        let sizeStr: String
        if e.isTMSnapshots {
            sizeStr = "\(e.snapshotCount) snaps"
        } else {
            sizeStr = "\(Int(e.size / 1_048_576)) MB"
        }
        var extra = ""
        if let note = cloneNote(reclaimable: e.size, logical: e.logicalSize) { extra += " (\(note))" }
        if e.requiresAdmin { extra += " [Admin]" }
        if !e.deletable { extra += " [Read-only]" }
        print(String(repeating: " ", count: max(0, 10 - sizeStr.count)) + sizeStr + "  " + (e.selected ? "✔" : "·")
              + "  [" + e.category + "] " + e.name + extra)
        if e.identifier.hasPrefix("deep:") {
            for u in e.paths { print("             " + shortPath(u.path)) }
        }
    }
    for w in scanner.warnings { print("  ! 无法读取 " + shortPath(w)) }
    print("warnings: \(scanner.warnings.count)")
    exit(0)
}

// 自测：./VibeCleaner --selftest-nested  验证多层级树部分勾选清理 + APFS 克隆去重统计
if CommandLine.arguments.contains("--selftest-nested") {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: "/private/tmp/mc-selftest-\(getpid())")
    func mk(_ rel: String) {
        try? fm.createDirectory(at: root.appendingPathComponent(rel), withIntermediateDirectories: true)
        fm.createFile(atPath: root.appendingPathComponent(rel + "/f.txt").path, contents: Data("x".utf8))
    }
    mk("a/x/m"); mk("a/x/n"); mk("a/y"); mk("b/z"); mk("c/w")
    func present(_ rel: String) -> Bool { fm.fileExists(atPath: root.appendingPathComponent(rel).path) }
    let e = CacheEntry(name: "t", identifier: "t", category: Cat.temp, paths: [root])
    func load() {
        e.itemsAreChildren = true
        let a = CacheItem(url: root.appendingPathComponent("a"), name: "a", size: 15, selected: false, entry: e)
        let ax = CacheItem(url: root.appendingPathComponent("a/x"), name: "x", size: 10, selected: false, entry: e)
        ax.depth = 2; ax.parent = a
        let axm = CacheItem(url: root.appendingPathComponent("a/x/m"), name: "m", size: 4, selected: false, entry: e)
        axm.depth = 3; axm.parent = ax
        let axn = CacheItem(url: root.appendingPathComponent("a/x/n"), name: "n", size: 6, selected: false, entry: e)
        axn.depth = 3; axn.parent = ax
        ax.children = [axm, axn]
        let ay = CacheItem(url: root.appendingPathComponent("a/y"), name: "y", size: 5, selected: false, entry: e)
        ay.depth = 2; ay.parent = a
        a.children = [ax, ay]

        let b = CacheItem(url: root.appendingPathComponent("b"), name: "b", size: 10, selected: false, entry: e)
        let bz = CacheItem(url: root.appendingPathComponent("b/z"), name: "z", size: 10, selected: false, entry: e)
        bz.depth = 2; bz.parent = b
        b.children = [bz]

        let c = CacheItem(url: root.appendingPathComponent("c"), name: "c", size: 10, selected: false, entry: e)
        let cw = CacheItem(url: root.appendingPathComponent("c/w"), name: "w", size: 10, selected: false, entry: e)
        cw.depth = 2; cw.parent = c
        c.children = [cw]

        e.items = [a, b, c]
    }
    var ok = true
    func check(_ name: String, _ cond: Bool) { print((cond ? "PASS " : "FAIL ") + name); if !cond { ok = false } }
    load()
    // 只勾 3 级节点 a/x/m：a/x、a、条目均应为 mixed，只删 a/x/m
    let a = e.items![0]; let ax = a.children![0]; let axm = ax.children![0]
    axm.setAll(true); axm.syncAncestors()
    check("a/x 为 mixed", ax.checkState == .mixed)
    check("a 为 mixed", a.checkState == .mixed)
    check("条目为 mixed", e.checkState == .mixed)
    check("已选大小只算 a/x/m = 4", e.selectedSize == 4)
    _ = Cleaner.clean(e)
    check("a/x/m 被删", !present("a/x/m"))
    check("a/x/n 保留", present("a/x/n"))
    check("a/y 保留", present("a/y"))
    check("b、c 保留", present("b/z") && present("c/w"))
    // 整个勾 b：b 整个删除
    load(); e.items![1].setAll(true); e.items![1].syncAncestors()
    check("b 为 on", e.items![1].checkState == .on)
    _ = Cleaner.clean(e)
    check("b 整个被删", !present("b"))
    check("a/x/n、c 保留", present("a/x/n") && present("c/w"))
    // APFS 克隆去重验证：同目录 3 份 1MB 克隆，逻辑 3MB，可释放 1MB；若外置 1 份，子目录内 2 份可释放 0
    let cloneRoot = root.appendingPathComponent("clones")
    let subDir = cloneRoot.appendingPathComponent("sub")
    try? fm.createDirectory(at: subDir, withIntermediateDirectories: true)
    let f1 = cloneRoot.appendingPathComponent("orig.bin")
    let f2 = subDir.appendingPathComponent("c1.bin")
    let f3 = subDir.appendingPathComponent("c2.bin")
    fm.createFile(atPath: f1.path, contents: Data(repeating: 0xAB, count: 1_048_576))
    let cp1 = Process(); cp1.executableURL = URL(fileURLWithPath: "/bin/cp"); cp1.arguments = ["-c", f1.path, f2.path]; try? cp1.run(); cp1.waitUntilExit()
    let cp2 = Process(); cp2.executableURL = URL(fileURLWithPath: "/bin/cp"); cp2.arguments = ["-c", f1.path, f3.path]; try? cp2.run(); cp2.waitUntilExit()
    if cp1.terminationStatus == 0 && cp2.terminationStatus == 0 {
        let allM = SizeCalculator.sizeOf(cloneRoot)
        let subM = SizeCalculator.sizeOf(subDir)
        check("全克隆目录逻辑 >= 3MB", allM.logicalSize >= 3 * 1_048_576)
        check("全克隆目录去重后约 1MB (=\(allM.size))", allM.size >= 1_048_576 && allM.size < 1_500_000)
        check("仅含部分克隆子目录逻辑 >= 2MB", subM.logicalSize >= 2 * 1_048_576)
        check("仅含部分克隆子目录可释放为 0 (=\(subM.size))", subM.size == 0)
    }
    try? fm.removeItem(at: root)
    print(ok ? "ALL PASS" : "SOME FAILED")
    exit(ok ? 0 : 1)
}

let application = NSApplication.shared
application.setActivationPolicy(.regular)
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.run()
