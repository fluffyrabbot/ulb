import Foundation
import LikeButtonCore
import LikeButtonHost
import Testing
@testable import LikeButtonMacOS

@MainActor
@Suite struct ObservableSettingTests {
    @Test func aValueSetAsItStandsIsNotWrittenAndOneSetElsewhereIsToldOf() {
        var backing = "horizontal"
        var writes = 0
        var changes = 0
        let setting = ObservableSetting(
            read: { backing },
            write: {
                writes += 1
                backing = $0
            },
            onChange: { _ in changes += 1 }
        )

        #expect(setting.value == "horizontal")
        setting.value = "horizontal"
        #expect(writes == 0)
        #expect(changes == 0)

        setting.value = "vertical"
        #expect(backing == "vertical")
        #expect(writes == 1)
        #expect(changes == 1)

        // What another process set is read at once; `refresh` is what tells of it.
        nonisolated(unsafe) var announcements = 0
        withObservationTracking { _ = setting.value } onChange: { announcements += 1 }
        backing = "horizontal"
        #expect(announcements == 0)
        setting.refresh()
        #expect(announcements == 1)
        #expect(setting.value == "horizontal")
        #expect(writes == 1)
    }
}
