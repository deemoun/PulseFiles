// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import PulseFilesServices
import PulseFilesUtilities

private final class BrowserNode: NSObject {
    let name: String
    let folder: Bool
    let url: URL?
    var children: [BrowserNode]?
    init(_ name: String, folder: Bool, url: URL? = nil) {
        self.name = name
        self.folder = folder
        self.url = url
    }
}

private final class BrowserOutline: NSOutlineView {
    var activate: (() -> Void)?
    var back: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: activate?()
        case 51: back?()
        default: super.keyDown(with: event)
        }
    }
}

@MainActor
final class NavigationBrowser: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let root: BrowserNode
    private let outline = BrowserOutline()
    private let status = NSTextField(labelWithString: "")
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 400),
                                styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    private let load: (BrowserNode) async throws -> [BrowserNode]
    private let open: ((URL) -> Void)?
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    @discardableResult
    static func showTree(_ url: URL, in window: NSWindow, children: @escaping (URL) async throws -> [URL],
                         open: @escaping (URL) -> Void) -> NSPanel {
        let root = BrowserNode(url.path, folder: true, url: url)
        let browser = NavigationBrowser(root: root, open: open) { node in
            guard let url = node.url else { return [] }
            return try await children(url).map { BrowserNode($0.lastPathComponent, folder: true, url: $0) }
        }
        browser.present("Directory Tree".localized, in: window)
        return browser.panel
    }

    static func showArchive(_ url: URL, in window: NSWindow, service: ArchiveOperationService) {
        let root = BrowserNode(url.lastPathComponent, folder: true)
        let browser = NavigationBrowser(root: root, open: nil) { _ in
            let worker = Task.detached(priority: .userInitiated) {
                try archiveNodes(service.listing(at: url))
            }
            return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        }
        browser.present("Browse ZIP".localized, in: window)
    }

    private nonisolated static func archiveNodes(_ entries: [(path: String, size: UInt64, isDirectory: Bool)]) throws -> [BrowserNode] {
        let root = BrowserNode("", folder: true)
        root.children = []
        struct ChildKey: Hashable {
            let parent: ObjectIdentifier
            let name: Substring
        }
        var nodes: [ChildKey: BrowserNode] = [:]
        for entry in entries {
            try Task.checkCancellation()
            var parent = root
            let parts = entry.path.split(separator: "/")
            for (index, part) in parts.enumerated() {
                let key = ChildKey(parent: ObjectIdentifier(parent), name: part)
                let folder = index < parts.count - 1 || entry.isDirectory
                if let existing = nodes[key] {
                    guard existing.folder == folder else { throw ArchiveOperationError.malformedArchive }
                    parent = existing
                    continue
                }
                guard nodes.count < 100_000 else { throw ArchiveOperationError.itemLimitExceeded(100_000) }
                let label = folder ? String(part) : String(part) + "   " + ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file)
                let node = BrowserNode(label, folder: folder)
                if folder { node.children = [] }
                parent.children?.append(node)
                nodes[key] = node
                parent = node
            }
        }
        return root.children ?? []
    }

    private init(root: BrowserNode, open: ((URL) -> Void)?, load: @escaping (BrowserNode) async throws -> [BrowserNode]) {
        self.root = root
        self.open = open
        self.load = load
    }

    private func present(_ title: String, in window: NSWindow) {
        guard window.attachedSheet == nil else { return }
        panel.title = title
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.dataSource = self
        outline.delegate = self
        outline.setAccessibilityLabel(title)
        outline.setAccessibilityIdentifier("navigationBrowserOutline")
        outline.target = self
        outline.doubleAction = #selector(activateRow)
        outline.activate = { [weak self] in self?.activateRow() }
        outline.back = { [weak self] in self?.back() }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = outline
        let close = NSButton(title: "Close".localized, target: self, action: #selector(dismiss))
        close.keyEquivalent = "\u{1b}"
        let stack = NSStackView(views: [status, scroll, close])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = .init(top: 12, left: 12, bottom: 12, right: 12)
        panel.contentView = stack
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        panel.initialFirstResponder = outline
        window.beginSheet(panel) { [self] _ in
            tasks.values.forEach { $0.cancel() }
            tasks.removeAll()
        }
        outline.reloadData()
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        _ = outlineView(outline, shouldExpandItem: root)
    }

    @objc private func dismiss() { panel.sheetParent?.endSheet(panel) }

    private func back() {
        guard let node = outline.item(atRow: outline.selectedRow) as? BrowserNode, node !== root else { dismiss(); return }
        if let parent = outline.parent(forItem: node) as? BrowserNode {
            outline.collapseItem(parent)
            outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: parent)), byExtendingSelection: false)
        }
    }

    @objc private func activateRow() {
        guard let node = outline.item(atRow: outline.selectedRow) as? BrowserNode else { return }
        if let open, let url = node.url { dismiss(); open(url); return }
        if node.folder {
            if outline.isItemExpanded(node) { outline.collapseItem(node) } else { outline.expandItem(node) }
        }
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? BrowserNode)?.folder == true }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? 1 : (item as? BrowserNode)?.children?.count ?? 0
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? BrowserNode, let children = node.children { return children[index] }
        return root
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        NSTextField(labelWithString: (item as? BrowserNode)?.name ?? "")
    }
    func outlineView(_ outlineView: NSOutlineView, shouldExpandItem item: Any) -> Bool {
        guard let node = item as? BrowserNode else { return false }
        if node.children != nil { return true }
        let id = ObjectIdentifier(node)
        guard tasks[id] == nil else { return false }
        status.stringValue = "Loading…".localized
        tasks[id] = Task {
            defer { tasks[id] = nil }
            do {
                let children = try await load(node)
                try Task.checkCancellation()
                node.children = children
                outline.reloadItem(node)
                outline.expandItem(node)
                status.stringValue = children.isEmpty ? "Empty folder".localized : ""
            } catch {
                if !Task.isCancelled { status.stringValue = error.localizedDescription }
            }
        }
        return false
    }
}
