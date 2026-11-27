// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonHost
import Observation

/// Observable read/write binding over a persistent setting stored in `UserDefaults` or `HostSettingsStore`.
@MainActor
@Observable
final class ObservableSetting<Value: Equatable> {
    @ObservationIgnored private let read: () -> Value
    @ObservationIgnored private let write: (Value) -> Void
    @ObservationIgnored var onChange: (Value) -> Void

    init(
        read: @escaping () -> Value,
        write: @escaping (Value) -> Void,
        onChange: @escaping (Value) -> Void = { _ in }
    ) {
        self.read = read
        self.write = write
        self.onChange = onChange
    }

    var value: Value {
        get {
            access(keyPath: \.value)
            return read()
        }
        set {
            guard newValue != read() else { return }
            withMutation(keyPath: \.value) { write(newValue) }
            onChange(newValue)
        }
    }

    /// Notifies observers after an external process updated the underlying store.
    func refresh() {
        withMutation(keyPath: \.value) {}
    }

    static func hostSetting(
        _ settings: HostSettingsStore,
        keyPath: WritableKeyPath<HostSettings, Value>,
        onChange: @escaping (Value) -> Void = { _ in }
    ) -> ObservableSetting<Value> {
        ObservableSetting(
            read: { settings.read()[keyPath: keyPath] },
            write: { newValue in
                settings.mutateLoggingFailure { $0[keyPath: keyPath] = newValue }
            },
            onChange: onChange
        )
    }
}
