import Foundation
import Testing
@testable import LikeButtonMacOS

private final class StubLoginItemService: LoginItemService, @unchecked Sendable {
    var status: LoginItemStatus
    var registerError: (any Error)?
    var unregisterError: (any Error)?
    var registerCalls = 0
    var unregisterCalls = 0
    var openSystemSettingsCalls = 0

    init(status: LoginItemStatus = .notRegistered) {
        self.status = status
    }

    func register() throws {
        registerCalls += 1
        if let registerError { throw registerError }
        status = .enabled
    }

    func unregister() throws {
        unregisterCalls += 1
        if let unregisterError { throw unregisterError }
        status = .notRegistered
    }

    func openSystemSettings() {
        openSystemSettingsCalls += 1
    }
}

@MainActor
@Suite struct LoginItemTests {
    @Test func enablingAndDisablingUpdateTheServiceAndStatus() {
        let service = StubLoginItemService(status: .notRegistered)
        let controller = LoginItemController(service: service)
        #expect(!controller.isEnabled)
        #expect(controller.statusNote == nil)
        #expect(!controller.needsSystemSettingsApproval)

        controller.isEnabled = true
        #expect(service.registerCalls == 1)
        #expect(controller.status == .enabled)
        #expect(controller.isEnabled)
        #expect(controller.statusNote == nil)

        controller.isEnabled = false
        #expect(service.unregisterCalls == 1)
        #expect(controller.status == .notRegistered)
        #expect(!controller.isEnabled)
    }

    @Test func requiresApprovalShowsGuidanceAndOpensSystemSettings() {
        let service = StubLoginItemService(status: .requiresApproval)
        let controller = LoginItemController(service: service)
        #expect(controller.isEnabled)
        #expect(controller.needsSystemSettingsApproval)
        #expect(controller.statusNote == "Allow Universal Like Button under Login Items in System Settings.")

        controller.openSystemSettings()
        #expect(service.openSystemSettingsCalls == 1)

        service.status = .enabled
        controller.refresh()
        #expect(controller.status == .enabled)
        #expect(!controller.needsSystemSettingsApproval)
        #expect(controller.statusNote == nil)
    }

    @Test func errorsSurfaceAndClearOnNextSuccessOrRefresh() {
        let service = StubLoginItemService(status: .notRegistered)
        service.registerError = CocoaError(.fileWriteNoPermission)
        let controller = LoginItemController(service: service)

        controller.setEnabled(true)
        #expect(controller.status == .notRegistered)
        #expect(controller.errorMessage != nil)
        #expect(controller.statusNote == controller.errorMessage)
        #expect(!controller.needsSystemSettingsApproval)

        service.registerError = nil
        controller.setEnabled(true)
        #expect(controller.status == .enabled)
        #expect(controller.errorMessage == nil)
        #expect(controller.statusNote == nil)

        service.unregisterError = CocoaError(.fileWriteNoPermission)
        controller.setEnabled(false)
        #expect(controller.errorMessage != nil)
        controller.refresh()
        #expect(controller.errorMessage == nil)
    }
}
