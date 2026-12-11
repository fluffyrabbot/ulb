import AppKit
import LikeButtonApplicationInterface
import LikeButtonCore
import LikeButtonHost
import PermissionGuide
import Testing
@testable import LikeButtonMacOS

/// A permission's state in the system, as a test sets it.
@MainActor
private final class SystemPermission {
    var standing: SettingsPermission.Standing = .unrequested
    var isOffered = true
    /// Where the prompt leaves the permission once answered.
    var answer: SettingsPermission.Standing = .refused
    var requestCount = 0

    func permission(id: String = "speech-recognition") -> SettingsPermission {
        SettingsPermission(
            id: id,
            title: "Transcribe speech in saved clips",
            purpose: "Words spoken in saved audio and video are found by a search.",
            requestTitle: "Allow Speech Recognition",
            list: .speechRecognition,
            isOffered: { self.isOffered },
            standing: { self.standing },
            request: {
                self.requestCount += 1
                self.standing = self.answer
            }
        )
    }
}

@MainActor
@Suite struct SettingsPermissionTests {
    @Test func macOSIsAskedOnceAndARefusalIsGuidedToSystemSettings() async {
        let system = SystemPermission()
        let guide = StubSettingsGuide()
        let controller = SettingsPermissionController(
            permission: system.permission(), features: ProFeatures(capabilities: .openSource), guide: guide
        )
        #expect(controller.standing == .unrequested)

        await controller.request()
        #expect(system.requestCount == 1)
        #expect(controller.standing == .refused)
        #expect(guide.shownCount == 0)
        #expect(controller.instruction == guide.instruction)

        // A refused permission is not asked for again: only System Settings grants it now.
        await controller.request()
        #expect(system.requestCount == 1)

        controller.openSystemSettings()
        #expect(guide.shownCount == 1)
        system.standing = .granted
        guide.grant()
        #expect(controller.standing == .granted)
    }

    @Test func aPermissionGrantedElsewhereIsReadAgainOnRefresh() {
        let system = SystemPermission()
        system.standing = .refused
        let controller = SettingsPermissionController(
            permission: system.permission(), features: ProFeatures(capabilities: .openSource), guide: StubSettingsGuide()
        )
        system.standing = .granted
        #expect(controller.standing == .refused)
        controller.refresh()
        #expect(controller.standing == .granted)
    }

    @Test func gettingStartedEndsWithStartingAtLoginAndThePermissionsOfferedNow() {
        let features = ProFeatures(capabilities: .openSource)
        let offered = SystemPermission()
        let withheld = SystemPermission()
        withheld.isOffered = false
        let permissions = [
            SettingsPermissionController(permission: withheld.permission(id: "withheld"), features: features, guide: StubSettingsGuide()),
            SettingsPermissionController(permission: offered.permission(id: "offered"), features: features, guide: StubSettingsGuide()),
        ]

        #expect(
            GettingStartedView.followUpSteps(for: .manualFolders, offering: permissions)
                == [.dragOntoButton, .location, .startAtLogin, .permission(id: "offered")]
        )
        let emphases: [OnboardingEmphasis?] = [nil] + OnboardingEmphasis.allCases.map(Optional.some)
        for emphasis in emphases {
            let steps = GettingStartedView.followUpSteps(for: emphasis, offering: [])
            #expect(steps.suffix(2) == [.location, .startAtLogin], "for \(String(describing: emphasis))")
            #expect(Set(steps).count == steps.count)
        }

        withheld.isOffered = true
        #expect(GettingStartedView.followUpSteps(for: .manualFolders, offering: permissions).suffix(2)
            == [.permission(id: "withheld"), .permission(id: "offered")])
    }

    @Test func gettingStartedDrawsAPermissionInEachStanding() throws {
        let temporary = try TemporaryStore()
        let (preferences, remove) = try temporaryPreferences()
        defer { remove() }
        let features = ProFeatures(capabilities: .openSource)
        let standings: [SettingsPermission.Standing] = [.unrequested, .refused, .granted, .restricted]
        let systems = standings.map { standing in
            let system = SystemPermission()
            system.standing = standing
            return system
        }
        let permissions = systems.enumerated().map { index, system in
            SettingsPermissionController(
                permission: system.permission(id: "permission-\(index)"), features: features, guide: StubSettingsGuide()
            )
        }
        let window = GettingStartedWindow(
            catalog: ReactionCatalog(store: temporary.store, settings: temporary.settings), chooseReactions: {},
            connection: BrowserConnection(settings: temporary.settings, registration: .registered(["Google Chrome"])) {
                BrowserIntegration.Installation()
            },
            recording: RecordingController(settings: temporary.settings, preferences: preferences),
            storeLocation: StoreLocationController(
                directory: temporary.store.rootDirectory, setting: StoreLocationSetting(settings: temporary.settings)
            ),
            loginItem: LoginItemController(service: FixedLoginItemService(status: .requiresApproval), guide: StubSettingsGuide()),
            permissions: permissions
        )
        defer { window.close() }
        let content = try #require(window.contentView)
        content.layoutSubtreeIfNeeded()
        #expect(content.fittingSize.width == GettingStartedView.width)
        #expect(content.fittingSize.height > 300)
    }
}

/// A login item that stays as it is.
private struct FixedLoginItemService: LoginItemService {
    let status: LoginItemStatus
    func register() throws {}
    func unregister() throws {}
}
