// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import PulseFilesAppCoordination
import PulseFilesModels

final class PaneArrangementCoordinator: NSObject, NSSplitViewDelegate {
    struct Inputs {
        let root: NSSplitView
        let panes: NSSplitView
        let paneView: (PaneID) -> NSView
    }

    private let inputs: Inputs
    private let persistSidebarWidth: () -> Void

    init(inputs: Inputs, persistSidebarWidth: @escaping () -> Void) {
        self.inputs = inputs
        self.persistSidebarWidth = persistSidebarWidth
    }

    func installAsDelegate() {
        inputs.root.delegate = self
    }

    func apply(_ route: PaneArrangementRoute) {
        inputs.panes.arrangedSubviews.forEach {
            inputs.panes.removeArrangedSubview($0)
            $0.removeFromSuperview()
        }
        route.visiblePanes.forEach { inputs.panes.addArrangedSubview(inputs.paneView($0)) }
        inputs.panes.superview?.layoutSubtreeIfNeeded()
        if route.hasOppositePane, inputs.panes.bounds.width > 0 {
            inputs.panes.setPosition(max(260, inputs.panes.bounds.width / 2), ofDividerAt: 0)
        }
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard notification.object as? NSSplitView === inputs.root else { return }
        persistSidebarWidth()
    }
}
