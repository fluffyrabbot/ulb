import Foundation
import PermissionGuide
import Testing
@testable import LikeButtonMacOS

private final class StubLoginItemService: LoginItemService, @unchecked Sendable {
    var status: LoginItemStatus
    /// What macOS answers once the item is registered: approval wanted, where the person
    /// had switched the application off under App Background Activity.
    var statusAfterRegister = LoginItemStatus.enabled
    var registerError: (any Error)?
    var unregisterError: (any Error)?
    var registerCalls = 0
    var unregisterCalls = 0

    init(status: LoginItemStatus = .notRegistered) {
        self.status = status
    }

    func register() throws {
        registerCalls += 1
        if let registerError { throw registerError }
        status = statusAfterRegister
    }

    func unregister() throws {
        unregisterCalls += 1
        if let unregisterError { throw unregisterError }
        status = .notRegistered
    }
}

@MainActor
@Suite struct LoginItemTests {
    @Test func enablingAndDisablingUpdateTheServiceAndStatus() {
        let service = StubLoginItemService(status: .notRegistered)
        let guide = StubSettingsGuide()
        let controller = LoginItemController(service: service, guide: guide)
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
        #expect(guide.shownCount == 0)
    }

    @Test func requiresApprovalSaysWhatToSwitchOnAndGuidesThere() {
        let service = StubLoginItemService(status: .requiresApproval)
        let guide = StubSettingsGuide()
        let controller = LoginItemController(service: service, guide: guide)
        #expect(controller.isEnabled)
        #expect(controller.needsSystemSettingsApproval)
        #expect(controller.statusNote == guide.instruction)

        controller.openSystemSettings()
        #expect(guide.shownCount == 1)

        service.status = .enabled
        guide.grant()
        #expect(controller.status == .enabled)
        #expect(!controller.needsSystemSettingsApproval)
        #expect(controller.statusNote == nil)
    }

    @Test func turningOnAnItemMacOSHoldsForApprovalGoesStraightToTheGuide() {
        let service = StubLoginItemService(status: .notRegistered)
        service.statusAfterRegister = .requiresApproval
        let guide = StubSettingsGuide()
        let controller = LoginItemController(service: service, guide: guide)

        controller.isEnabled = true
        #expect(controller.status == .requiresApproval)
        #expect(guide.shownCount == 1)

        // Turned off again, nothing is guided to.
        controller.isEnabled = false
        #expect(guide.shownCount == 1)
    }

    @Test func theLiveGuideSaysToSwitchTheApplicationOnAmongTheBackgroundSwitches() {
        let controller = LoginItemController(service: StubLoginItemService(status: .requiresApproval))
        let list = SettingsList.appBackgroundActivity()
        #expect(controller.statusNote?.hasPrefix("Switch on ") == true)
        #expect(controller.statusNote?.hasSuffix(" under \(list.name) in System Settings.") == true)
    }

    @Test func errorsSurfaceAndClearOnNextSuccessOrRefresh() {
        let service = StubLoginItemService(status: .notRegistered)
        service.registerError = CocoaError(.fileWriteNoPermission)
        let controller = LoginItemController(service: service, guide: StubSettingsGuide())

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
