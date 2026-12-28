// SPDX-License-Identifier: GPL-3.0-only

import LikeButtonHost
import Observation

/// Observable read/write binding over a persistent setting stored in `UserDefaults` or `HostSettingsStore`.
@MainActor
@Observable
final class ObservableSetting<Value: Equatable> {
    @ObservationIgnored private let read: () -> Value
    @ObservationIgnored private let write: (Value) -> Void
    @ObservationIgnored private let cachesValue: Bool
    @ObservationIgnored private var cachedValue: Value
    @ObservationIgnored var onChange: (Value) -> Void

    init(
        read: @escaping () -> Value,
        write: @escaping (Value) -> Void,
        cached: Bool = false,
        onChange: @escaping (Value) -> Void = { _ in }
    ) {
        self.read = read
        self.write = write
        self.cachesValue = cached
        self.cachedValue = read()
        self.onChange = onChange
    }

    var value: Value {
        get {
            access(keyPath: \.value)
            return cachesValue ? cachedValue : read()
        }
        set {
            let current = cachesValue ? cachedValue : read()
            guard newValue != current else { return }
            withMutation(keyPath: \.value) {
                write(newValue)
                if cachesValue { cachedValue = read() }
            }
            onChange(cachesValue ? cachedValue : newValue)
        }
    }

    /// Notifies observers after an external process updated the underlying store.
    func refresh() {
        withMutation(keyPath: \.value) {
            if cachesValue { cachedValue = read() }
        }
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
            cached: true,
            onChange: onChange
        )
    }
}
