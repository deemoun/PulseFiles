// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import PulseFilesModels
import PulseFilesServices
import PulseFilesUtilities

@MainActor
final class ComparisonSheet: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private var rows: [PaneComparison.Row] = []
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private let verify = NSButton()
    private var task: Task<Void, Never>?
    private var verifyPair: ((URL, URL) throws -> Bool)?

    static func present(in parent: NSWindow, left: [FileItem], right: [FileItem], includeHidden: Bool, policy: SandboxFileAccessPolicy) {
        guard parent.attachedSheet == nil else { return }
        let controller = ComparisonSheet()
        let window = NSWindow(contentViewController: controller)
        window.title = "Compare Panes".localized
        window.initialFirstResponder = controller.table
        controller.verifyPair = { try PaneComparison.identical($0, $1, policy: policy) }
        controller.status.stringValue = "Comparing…".localized
        parent.beginSheet(window) { [controller] _ in controller.task?.cancel() }
        controller.run({ try PaneComparison.rows(left: left, right: right, includeHidden: includeHidden) }) { rows in
            controller.rows = rows
            controller.table.reloadData()
            controller.status.stringValue = rows.isEmpty ? "No entries to compare".localized : ""
        }
    }

    private func run<T>(_ operation: @escaping () throws -> T, completion: @escaping (T) -> Void) {
        task?.cancel()
        task = Task {
            let worker = Task.detached(priority: .userInitiated) { try operation() }
            do {
                let value = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                if !Task.isCancelled { completion(value) }
            } catch {
                if !Task.isCancelled { status.stringValue = error.localizedDescription }
            }
        }
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 680, height: 440))
        for (key, title, width) in [("name", "Name", 390), ("result", "Comparison", 230)] {
            let column = NSTableColumn(identifier: .init(key))
            column.title = title.localized
            column.width = CGFloat(width)
            table.addTableColumn(column)
        }
        table.delegate = self
        table.dataSource = self
        table.setAccessibilityLabel("Compare Panes".localized)
        table.setAccessibilityIdentifier("paneComparisonResults")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        verify.title = "Verify File Contents".localized
        verify.target = self
        verify.action = #selector(verifySelected)
        verify.isEnabled = false
        let close = NSButton(title: "Close".localized, target: self, action: #selector(closeSheet))
        close.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [verify, close])
        let stack = NSStackView(views: [scroll, status, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor)])
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
        cell.identifier = id
        cell.lineBreakMode = .byTruncatingMiddle
        cell.stringValue = id.rawValue == "name" ? rows[row].name : rows[row].status.rawValue.localized
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !rows.isEmpty else { return }
        task?.cancel()
        verify.isEnabled = rows.indices.contains(table.selectedRow) && rows[table.selectedRow].left != nil
        status.stringValue = ""
    }

    @objc private func verifySelected() {
        guard rows.indices.contains(table.selectedRow), let verifyPair else { return }
        let row = rows[table.selectedRow]
        guard let left = row.left, let right = row.right else { return }
        status.stringValue = "Verifying…".localized
        run({ try verifyPair(left, right) }) { [weak self] equal in
            self?.status.stringValue = (equal ? "Identical contents" : "Different contents").localized
        }
    }

    @objc private func closeSheet() {
        task?.cancel()
        if let window = view.window { window.sheetParent?.endSheet(window) }
    }
}
