import AppKit
import Testing
@testable import AgentTrace

@MainActor
@Test func settingsFitCompactDisplays() throws {
    _ = NSApplication.shared
    let controller = SettingsViewController()
    let container = AgentTraceApp.settingsContent(controller, availableHeight: 640)
    let scroll = try #require(container.view as? NSScrollView)
    #expect(scroll.frame.height <= 580)
    #expect(scroll.documentView === controller.view)
    #expect(controller.view.fittingSize.width <= 360)
    #expect(scroll.contentView.bounds.maxY == controller.view.bounds.maxY)
}
