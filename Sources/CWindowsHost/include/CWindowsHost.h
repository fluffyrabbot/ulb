// SPDX-License-Identifier: MIT
// Host-only Windows primitives for native messaging registration, parent process
// inspection, and DNS address resolution. Empty on every other platform.
#ifndef C_WINDOWS_HOST_H
#define C_WINDOWS_HOST_H

#if defined(_WIN32)
#include <stdint.h>

#define WINDOWS_HOST_FAILED 1

/// Reads one available chunk, returning zero at EOF or -1 on failure.
int32_t windows_read_available(int32_t descriptor, uint8_t *buffer, uint32_t capacity);

/// Writes the unnamed `REG_SZ` value of `key` under `HKEY_CURRENT_USER`, creating
/// intermediate keys as needed. Returns 0 on success.
int32_t windows_set_registry_value(const uint16_t *key, const uint16_t *value);

/// Reads the unnamed `REG_SZ` value of `key` under `HKEY_CURRENT_USER` into `buffer`,
/// which holds `capacity` UTF-16 code units. Returns the length in UTF-16 code units
/// excluding the terminating NUL, or 0 if absent, non-string, or truncated.
uint32_t windows_get_registry_value(const uint16_t *key, uint16_t *buffer, uint32_t capacity);

/// Deletes `key` under `HKEY_CURRENT_USER`. Returns 1 if removed, 0 if absent, or -1 on failure.
int32_t windows_delete_registry_key(const uint16_t *key);

/// Writes into `buffer` (`capacity` UTF-16 code units) the executable path of the
/// process that started this host, skipping an intermediate `cmd.exe` wrapper.
/// Returns the length in UTF-16 code units, or 0 when unavailable.
uint32_t windows_parent_executable(uint16_t *buffer, uint32_t capacity);

/// Resolves `host` via `GetAddrInfoW` into packed records `[family, addr_bytes...]`
/// where `family` is 4 (followed by 4 IPv4 bytes) or 6 (followed by 16 IPv6 bytes).
/// Returns total bytes written (> 0), or 0 on failure or truncation.
uint32_t windows_resolve_host_addresses(const uint16_t *host, uint8_t *buffer, uint32_t capacity);
#endif

#endif
