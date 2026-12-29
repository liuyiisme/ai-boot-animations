// Copyright (C) 2026 wynneceles. GNU GPL v3.
import AppKit
import UniformTypeIdentifiers

struct LibraryItem: Codable {
    let id: UUID
    let title: String
    let image: Bool
    var introApps: Set<String> = []
    var backgroundApps: Set<String> = []
    var alphaMovie: Bool? = nil
    // 明确标记开屏专用素材，普通导入视频仍可用作背景。
    var introOnly: Bool? = nil
    func supports(loop: Bool) -> Bool { loop ? introOnly != true : !image }
    var part: String { image ? "图片" : "视频" }
    var url: URL { MediaLibrary.folder.appendingPathComponent(id.uuidString).appendingPathExtension(image ? "png" : (alphaMovie == true ? "mov" : "mp4")) }
    var available: Bool {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isReadableKey]) else { return false }
        return info.isRegularFile == true && info.isSymbolicLink != true && info.isReadable == true
    }
}

// 旧版按用途和应用限制可选范围。迁移时只保留真正选中的位置。
private struct LegacyItem: Decodable {
    let id: UUID
    let title: String
    let image, loop: Bool
    let selected, apps: Set<String>
}

final class MediaLibrary {
    static var folder: URL { Config.dir.appendingPathComponent("Media/Library") }
    static var index: URL { folder.appendingPathComponent("library.json") }
    private(set) var items: [LibraryItem] = []
    private(set) var unreadable = false
    private var retired: [UUID: URL] = [:]
    init() {
        guard FileManager.default.fileExists(atPath: Self.index.path) else { return }
        do {
            let data = try Data(contentsOf: Self.index)
            let decoder = JSONDecoder()
            if let records = try? decoder.decode([LibraryItem].self, from: data) {
                items = records
            } else {
                for old in try decoder.decode([LegacyItem].self, from: data) {
                    guard old.loop || !old.image else { throw ImportFailure.catalog }
                    let active = old.selected.intersection(old.apps)
                    items.append(LibraryItem(id: old.id, title: uniqueTitle(old.title), image: old.image,
                                             introApps: old.loop ? [] : active, backgroundApps: old.loop ? active : []))
                }
            }
            guard Set(items.map(\.id)).count == items.count,
                  items.allSatisfy({ !$0.image || $0.introApps.isEmpty }) else { throw ImportFailure.catalog }
        } catch { items = []; unreadable = true }
    }
    func choices(loop: Bool) -> [LibraryItem] {
        items.filter { $0.supports(loop: loop) && $0.available }
    }
    func current(_ app: String, loop: Bool) -> LibraryItem? {
        items.first { $0.supports(loop: loop) && (loop ? $0.backgroundApps : $0.introApps).contains(app) && $0.available }
    }
    private func write(_ next: [LibraryItem]) throws {
        guard !unreadable else { throw ImportFailure.catalog }
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: Self.index, options: .atomic)
        items = next
    }
    func newItem(_ source: ImportSource) -> LibraryItem {
        let filename = source.url.deletingPathExtension().lastPathComponent
        let name = String(filename.components(separatedBy: .controlCharacters).joined(separator: " ").prefix(44))
        let base = name.isEmpty ? "自定义" : name
        return LibraryItem(id: UUID(), title: uniqueTitle(base), image: source.isImage)
    }
    private func uniqueTitle(_ base: String) -> String {
        let reserved = Set(["原版", "龙娘塔罗", "龙娘拔剑", "双剑", "月下舞剑"] + items.map(\.title))
        var title = base, index = 2
        while reserved.contains(title) { title = "\(base) (\(index))"; index += 1 }
        return title
    }
    func add(_ item: LibraryItem) throws {
        guard item.available, !items.contains(where: { $0.id == item.id }) else { throw ImportFailure.file }
        try write([item] + items)
    }
    func select(_ id: UUID?, for app: String, loop: Bool) throws {
        if let id, !choices(loop: loop).contains(where: { $0.id == id }) { throw ImportFailure.file }
        let slot = loop ? \LibraryItem.backgroundApps : \LibraryItem.introApps
        var next = items, changed = false
        for i in items.indices {
            if items[i].id == id { changed = next[i][keyPath: slot].insert(app).inserted || changed }
            else if next[i][keyPath: slot].remove(app) != nil { changed = true }
        }
        if changed { try write(next) }
    }
    func remove(_ id: UUID, confirmed: Bool, playing: Set<URL>) throws {
        guard confirmed, let old = items.first(where: { $0.id == id }) else { return }
        try write(items.filter { $0.id != id })
        if old.available { retired[id] = old.url }
        try collect(playing: playing)
    }
    func collect(playing: Set<URL>) throws {
        for (id, url) in retired where !playing.contains(url) {
            let fm = FileManager.default
            if fm.fileExists(atPath: url.path) {
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else { throw ImportFailure.file }
                try fm.removeItem(at: url)
            }
            retired[id] = nil
        }
    }
}

// 不把回车绑定到删除按钮，只有点右下角的确定才删除。
final class DeleteMediaDialog: NSObject {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 184),
                        styleMask: [.titled], backing: .buffered, defer: false)
    let confirm = NSButton(title: "确定", target: nil, action: nil)
    let cancel = NSButton(title: "取消", target: nil, action: nil)
    init(_ item: LibraryItem) {
        super.init()
        panel.title = "删除素材"
        let heading = NSTextField(labelWithString: "是否删除该素材？")
        heading.font = .boldSystemFont(ofSize: 15)
        heading.frame = NSRect(x: 24, y: 136, width: 380, height: 24)
        let name = NSTextField(labelWithString: "\(item.part) · \(item.title)")
        name.lineBreakMode = .byTruncatingMiddle
        name.frame = NSRect(x: 24, y: 107, width: 382, height: 21)
        let detail = NSTextField(wrappingLabelWithString: "这会从所有应用移除这份素材。选中它的应用会切回内置样式，原文件不受影响。")
        detail.textColor = .secondaryLabelColor
        detail.frame = NSRect(x: 24, y: 59, width: 382, height: 43)
        confirm.target = self; confirm.action = #selector(accept); confirm.hasDestructiveAction = true
        confirm.frame = NSRect(x: 319, y: 14, width: 94, height: 32)
        cancel.target = self; cancel.action = #selector(dismiss); cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: 222, y: 14, width: 94, height: 32)
        for v in [heading, name, detail, cancel, confirm] as [NSView] { panel.contentView?.addSubview(v) }
        panel.initialFirstResponder = cancel
    }
    @objc private func accept() { NSApp.stopModal(withCode: .OK) }
    @objc private func dismiss() { NSApp.stopModal(withCode: .cancel) }
    func run() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        panel.center(); defer { panel.orderOut(nil) }
        return NSApp.runModal(for: panel) == .OK
    }
}

final class ImportMenu: NSObject {
    unowned let app: AppDelegate
    let root = NSMenuItem(title: "自定义导入…", action: nil, keyEquivalent: "")
    let removal = NSMenuItem(title: "删除自定义素材", action: nil, keyEquivalent: "")
    private var progress: String?
    init(_ app: AppDelegate) {
        self.app = app
        super.init()
        root.target = self
        root.action = #selector(upload)
        root.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
        refresh()
    }
    func refresh() {
        let library = app.library
        root.title = library.unreadable ? "素材列表无法读取" : (progress ?? "自定义导入…")
        root.toolTip = library.unreadable ? ImportFailure.catalog.errorDescription : nil
        root.isEnabled = progress == nil && !library.unreadable
        removal.isHidden = library.items.isEmpty
        let menu = NSMenu()
        for item in library.items {
            let missing = item.available ? "" : "（文件已丢失）"
            let entry = menu.addItem(withTitle: "\(item.part) · \(item.title)\(missing)…",
                                     action: #selector(deleteItem(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = item.id
        }
        removal.submenu = menu
    }
    @objc private func deleteItem(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID, let item = app.library.items.first(where: { $0.id == id }),
              DeleteMediaDialog(item).run() else { return }
        do {
            try app.changeLibrary { try app.library.remove(id, confirmed: true, playing: app.activeMedia) }
            refresh()
        } catch { showError(error) }
    }
    private func showError(_ error: Error) {
        progress = nil; refresh()
        NSApp.activate(ignoringOtherApps: true); NSAlert(error: error).runModal()
    }
    @objc private func upload() {
        guard progress == nil, !app.library.unreadable else { return }
        let panel = NSOpenPanel()
        panel.title = "自定义导入"
        panel.prompt = "选择"
        panel.message = "所有应用都能选用导入的素材。MP4、MOV 可作开屏动画或循环背景，PNG、JPEG 可作静态背景。素材仅保存在本机。"
        panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, .png, .jpeg]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        progress = "正在读取素材…"; refresh()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try ImportSource(url) }
            DispatchQueue.main.async {
                do { try self.prepare(result.get()) } catch { self.showError(error) }
            }
        }
    }
    private func prepare(_ source: ImportSource) throws {
        var crop = Crop16(size: source.size)
        if crop.needsCrop {
            guard let selected = CropDialog(source).run() else { progress = nil; refresh(); return }
            crop = selected
        }
        let item = app.library.newItem(source)
        try FileManager.default.createDirectory(at: MediaLibrary.folder, withIntermediateDirectories: true)
        progress = "正在保存 \(item.title)…"; refresh()
        DispatchQueue.global(qos: .userInitiated).async { [crop] in
            let result = Result { try source.save(to: item.url, crop: crop) }
            DispatchQueue.main.async {
                do {
                    try result.get()
                    do { try self.app.changeLibrary { try self.app.library.add(item) } }
                    catch { try? FileManager.default.removeItem(at: item.url); throw error }
                    self.progress = nil; self.refresh()
                } catch { self.showError(error) }
            }
        }
    }
}
