// SPDX-License-Identifier: MIT
#if defined(_WIN32)
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <tlhelp32.h>
#include <io.h>
#include <string.h>
#include <wchar.h>

#include "CWindowsHost.h"

int32_t windows_read_available(int32_t descriptor, uint8_t *buffer, uint32_t capacity) {
    if (descriptor < 0 || buffer == NULL || capacity == 0 || capacity > INT32_MAX) return -1;
    intptr_t handle = _get_osfhandle(descriptor);
    if (handle == -1) return -1;
    DWORD count = 0;
    if (ReadFile((HANDLE)handle, buffer, capacity, &count, NULL)) return (int32_t)count;
    DWORD error = GetLastError();
    return (error == ERROR_BROKEN_PIPE || error == ERROR_HANDLE_EOF) ? 0 : -1;
}

int32_t windows_set_registry_value(const uint16_t *key, const uint16_t *value) {
    if (key == NULL || value == NULL) return WINDOWS_HOST_FAILED;
    size_t value_length = wcslen((const wchar_t *)value);
    if (value_length > (MAXDWORD / sizeof(wchar_t)) - 1) return WINDOWS_HOST_FAILED;
    HKEY handle;
    LSTATUS status = RegCreateKeyExW(
        HKEY_CURRENT_USER, (const wchar_t *)key, 0, NULL, REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, NULL, &handle, NULL
    );
    if (status != ERROR_SUCCESS) return WINDOWS_HOST_FAILED;
    DWORD size = (DWORD)((value_length + 1) * sizeof(wchar_t));
    status = RegSetValueExW(handle, NULL, 0, REG_SZ, (const BYTE *)value, size);
    RegCloseKey(handle);
    return status == ERROR_SUCCESS ? 0 : WINDOWS_HOST_FAILED;
}

uint32_t windows_get_registry_value(const uint16_t *key, uint16_t *buffer, uint32_t capacity) {
    if (key == NULL || buffer == NULL || capacity == 0 || capacity > MAXDWORD / sizeof(uint16_t)) return 0;
    DWORD bytes = capacity * (DWORD)sizeof(uint16_t);
    LSTATUS status = RegGetValueW(HKEY_CURRENT_USER, (const wchar_t *)key, NULL, RRF_RT_REG_SZ, NULL, buffer, &bytes);
    if (status != ERROR_SUCCESS || bytes < sizeof(uint16_t)) return 0;
    uint32_t length = (uint32_t)(bytes / sizeof(uint16_t)) - 1;
    return length < capacity ? length : 0;
}

int32_t windows_delete_registry_key(const uint16_t *key) {
    if (key == NULL) return -1;
    LSTATUS status = RegDeleteKeyW(HKEY_CURRENT_USER, (const wchar_t *)key);
    if (status == ERROR_SUCCESS) return 1;
    if (status == ERROR_FILE_NOT_FOUND) return 0;
    return -1;
}

static DWORD parent_of_in_snapshot(HANDLE snapshot, DWORD process) {
    PROCESSENTRY32W entry;
    entry.dwSize = sizeof(entry);
    if (!Process32FirstW(snapshot, &entry)) return 0;
    do {
        if (entry.th32ProcessID == process) return entry.th32ParentProcessID;
    } while (Process32NextW(snapshot, &entry));
    return 0;
}

uint32_t windows_parent_executable(uint16_t *buffer, uint32_t capacity) {
    if (buffer == NULL || capacity == 0) return 0;
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return 0;
    DWORD process = GetCurrentProcessId();
    uint32_t result = 0;
    for (int step = 0; step < 3; step++) {
        DWORD parent = parent_of_in_snapshot(snapshot, process);
        if (parent == 0) break;
        HANDLE handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, parent);
        if (handle == NULL) break;
        DWORD length = capacity;
        BOOL succeeded = QueryFullProcessImageNameW(handle, 0, (wchar_t *)buffer, &length);
        CloseHandle(handle);
        if (!succeeded || length >= capacity) break;
        buffer[length] = 0;
        const wchar_t *name = wcsrchr((const wchar_t *)buffer, L'\\');
        name = name == NULL ? (const wchar_t *)buffer : name + 1;
        if (_wcsicmp(name, L"cmd.exe") != 0) {
            result = length;
            break;
        }
        process = parent;
    }
    CloseHandle(snapshot);
    return result;
}

uint32_t windows_resolve_host_addresses(const uint16_t *host, uint8_t *buffer, uint32_t capacity) {
    if (host == NULL || buffer == NULL || capacity == 0) return 0;
    WSADATA wsa;
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) return 0;
    ADDRINFOW hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    ADDRINFOW *results = NULL;
    if (GetAddrInfoW((const wchar_t *)host, NULL, &hints, &results) != 0 || results == NULL) {
        WSACleanup();
        return 0;
    }
    uint32_t offset = 0;
    BOOL truncated = FALSE;
    for (ADDRINFOW *cur = results; cur != NULL; cur = cur->ai_next) {
        if (cur->ai_family == AF_INET && cur->ai_addr != NULL && cur->ai_addrlen >= sizeof(struct sockaddr_in)) {
            if (capacity - offset < 5) {
                truncated = TRUE;
                break;
            }
            const struct sockaddr_in *addr4 = (const struct sockaddr_in *)cur->ai_addr;
            buffer[offset++] = 4;
            memcpy(buffer + offset, &addr4->sin_addr, 4);
            offset += 4;
        } else if (cur->ai_family == AF_INET6 && cur->ai_addr != NULL && cur->ai_addrlen >= sizeof(struct sockaddr_in6)) {
            if (capacity - offset < 17) {
                truncated = TRUE;
                break;
            }
            const struct sockaddr_in6 *addr6 = (const struct sockaddr_in6 *)cur->ai_addr;
            buffer[offset++] = 6;
            memcpy(buffer + offset, &addr6->sin6_addr, 16);
            offset += 16;
        }
    }
    FreeAddrInfoW(results);
    WSACleanup();
    return truncated ? 0 : offset;
}
#else
typedef int c_windows_host_is_empty_here;
#endif
