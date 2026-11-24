#if defined(_WIN32)
#define COBJMACROS
#include <windows.h>
#include <objbase.h>
#include <shobjidl.h>
#include <shellapi.h>
#include <tlhelp32.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#include "CWindowsSystem.h"

static int32_t status_of(DWORD error) {
    switch (error) {
    case ERROR_SUCCESS:
        return 0;
    case ERROR_ALREADY_EXISTS:
    case ERROR_FILE_EXISTS:
        return WINDOWS_SYSTEM_EXISTS;
    // What a file system without named streams answers when asked for one.
    case ERROR_INVALID_NAME:
    case ERROR_INVALID_PARAMETER:
    case ERROR_INVALID_FUNCTION:
    case ERROR_NOT_SUPPORTED:
        return WINDOWS_SYSTEM_UNSUPPORTED;
    case ERROR_DISK_FULL:
    case ERROR_HANDLE_DISK_FULL:
        return WINDOWS_SYSTEM_NO_ROOM;
    default:
        return WINDOWS_SYSTEM_FAILED;
    }
}

/// The path of a file's stream, `path:name`, which the caller frees; NULL when there is no memory.
static wchar_t *stream_path(const uint16_t *path, const uint16_t *name) {
    size_t path_length = wcslen((const wchar_t *)path);
    size_t name_length = wcslen((const wchar_t *)name);
    wchar_t *whole = calloc(path_length + 1 + name_length + 1, sizeof(wchar_t));
    if (whole == NULL) return NULL;
    memcpy(whole, path, path_length * sizeof(wchar_t));
    whole[path_length] = L':';
    memcpy(whole + path_length + 1, name, name_length * sizeof(wchar_t));
    return whole;
}

int32_t windows_write_stream(const uint16_t *path, const uint16_t *name, const void *bytes, uint32_t count) {
    // Opening a stream of a file that does not exist would make the file.
    if (GetFileAttributesW((const wchar_t *)path) == INVALID_FILE_ATTRIBUTES) return WINDOWS_SYSTEM_FAILED;
    wchar_t *whole = stream_path(path, name);
    if (whole == NULL) return WINDOWS_SYSTEM_FAILED;
    HANDLE stream = CreateFileW(
        whole, GENERIC_WRITE, FILE_SHARE_READ, NULL, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL | FILE_FLAG_BACKUP_SEMANTICS, NULL
    );
    free(whole);
    if (stream == INVALID_HANDLE_VALUE) return status_of(GetLastError());
    DWORD written = 0;
    BOOL succeeded = count == 0 || WriteFile(stream, bytes, count, &written, NULL);
    DWORD error = succeeded ? ERROR_SUCCESS : GetLastError();
    CloseHandle(stream);
    if (!succeeded) return status_of(error);
    return written == count ? 0 : WINDOWS_SYSTEM_NO_ROOM;
}

int64_t windows_read_stream(const uint16_t *path, const uint16_t *name, void *buffer, uint32_t capacity) {
    wchar_t *whole = stream_path(path, name);
    if (whole == NULL) return -1;
    HANDLE stream = CreateFileW(
        whole, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL | FILE_FLAG_BACKUP_SEMANTICS, NULL
    );
    free(whole);
    if (stream == INVALID_HANDLE_VALUE) return -1;
    LARGE_INTEGER size;
    int64_t result = -1;
    if (GetFileSizeEx(stream, &size)) {
        result = size.QuadPart;
        if (buffer != NULL && capacity > 0 && size.QuadPart > 0) {
            DWORD wanted = size.QuadPart < (LONGLONG)capacity ? (DWORD)size.QuadPart : capacity;
            DWORD read = 0;
            if (!ReadFile(stream, buffer, wanted, &read, NULL) || read != wanted) result = -1;
        }
    }
    CloseHandle(stream);
    return result;
}

int32_t windows_rename_without_replacing(const uint16_t *source, const uint16_t *destination) {
    // With no flag to say otherwise, the move fails when the destination exists.
    return MoveFileExW((const wchar_t *)source, (const wchar_t *)destination, 0) ? 0 : status_of(GetLastError());
}

int32_t windows_entry_kind(const uint16_t *path) {
    DWORD attributes = GetFileAttributesW((const wchar_t *)path);
    if (attributes == INVALID_FILE_ATTRIBUTES) return WINDOWS_SYSTEM_ENTRY_ABSENT;
    if (attributes & FILE_ATTRIBUTE_HIDDEN) return WINDOWS_SYSTEM_ENTRY_HIDDEN;
    return attributes & FILE_ATTRIBUTE_DIRECTORY ? WINDOWS_SYSTEM_ENTRY_FOLDER : WINDOWS_SYSTEM_ENTRY_FILE;
}

int32_t windows_move_to_recycle_bin(const uint16_t *path) {
    HRESULT com = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    BOOL should_uninit = (com == S_OK || com == S_FALSE);
    if (FAILED(com) && com != RPC_E_CHANGED_MODE) return WINDOWS_SYSTEM_FAILED;

    IFileOperation *op = NULL;
    IShellItem *item = NULL;
    HRESULT hr = CoCreateInstance(&CLSID_FileOperation, NULL, CLSCTX_ALL, &IID_IFileOperation, (void **)&op);
    if (SUCCEEDED(hr) && op != NULL) {
        hr = IFileOperation_SetOperationFlags(
            op, FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI | FOFX_RECYCLEONDELETE
        );
        if (SUCCEEDED(hr)) {
            hr = SHCreateItemFromParsingName((const wchar_t *)path, NULL, &IID_IShellItem, (void **)&item);
        }
        if (SUCCEEDED(hr) && item != NULL) {
            hr = IFileOperation_DeleteItem(op, item, NULL);
        }
        if (SUCCEEDED(hr)) {
            hr = IFileOperation_PerformOperations(op);
        }
        BOOL aborted = FALSE;
        if (SUCCEEDED(hr)) {
            IFileOperation_GetAnyOperationsAborted(op, &aborted);
            if (aborted) hr = E_ABORT;
        }
    }
    if (item != NULL) IShellItem_Release(item);
    if (op != NULL) IFileOperation_Release(op);
    if (should_uninit) CoUninitialize();
    return SUCCEEDED(hr) ? 0 : WINDOWS_SYSTEM_FAILED;
}

int32_t windows_set_registry_value(const uint16_t *key, const uint16_t *value) {
    HKEY handle;
    LSTATUS status = RegCreateKeyExW(
        HKEY_CURRENT_USER, (const wchar_t *)key, 0, NULL, REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, NULL, &handle, NULL
    );
    if (status != ERROR_SUCCESS) return status_of((DWORD)status);
    DWORD size = (DWORD)((wcslen((const wchar_t *)value) + 1) * sizeof(wchar_t));
    status = RegSetValueExW(handle, NULL, 0, REG_SZ, (const BYTE *)value, size);
    RegCloseKey(handle);
    return status_of((DWORD)status);
}

uint32_t windows_get_registry_value(const uint16_t *key, uint16_t *buffer, uint32_t capacity) {
    if (key == NULL || buffer == NULL || capacity == 0) return 0;
    DWORD bytes = capacity * (DWORD)sizeof(uint16_t);
    LSTATUS status = RegGetValueW(HKEY_CURRENT_USER, (const wchar_t *)key, NULL, RRF_RT_REG_SZ, NULL, buffer, &bytes);
    if (status != ERROR_SUCCESS || bytes < sizeof(uint16_t)) return 0;
    uint32_t length = (uint32_t)(bytes / sizeof(uint16_t)) - 1;
    return length < capacity ? length : 0;
}

/// The process that started `process` within an already-captured process snapshot, or 0.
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
        if (!succeeded) break;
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

intptr_t windows_lock_file(const uint16_t *path) {
    HANDLE handle = CreateFileW(
        (const wchar_t *)path,
        GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL,
        OPEN_ALWAYS,
        FILE_ATTRIBUTE_HIDDEN,
        NULL
    );
    if (handle == INVALID_HANDLE_VALUE) return 0;
    OVERLAPPED overlapped;
    memset(&overlapped, 0, sizeof(overlapped));
    if (!LockFileEx(handle, LOCKFILE_EXCLUSIVE_LOCK, 0, MAXDWORD, MAXDWORD, &overlapped)) {
        CloseHandle(handle);
        return 0;
    }
    return (intptr_t)handle;
}

void windows_unlock_file(intptr_t raw_handle) {
    HANDLE handle = (HANDLE)raw_handle;
    if (handle == NULL || handle == INVALID_HANDLE_VALUE) return;
    OVERLAPPED overlapped;
    memset(&overlapped, 0, sizeof(overlapped));
    UnlockFileEx(handle, 0, MAXDWORD, MAXDWORD, &overlapped);
    CloseHandle(handle);
}

int32_t windows_file_identity(const uint16_t *path, uint32_t *volume_serial, uint64_t *file_index) {
    if (volume_serial == NULL || file_index == NULL) return WINDOWS_SYSTEM_FAILED;
    HANDLE handle = CreateFileW(
        (const wchar_t *)path,
        0,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL,
        OPEN_EXISTING,
        FILE_FLAG_BACKUP_SEMANTICS,
        NULL
    );
    if (handle == INVALID_HANDLE_VALUE) return WINDOWS_SYSTEM_FAILED;
    BY_HANDLE_FILE_INFORMATION info;
    BOOL ok = GetFileInformationByHandle(handle, &info);
    CloseHandle(handle);
    if (!ok) return WINDOWS_SYSTEM_FAILED;
    *volume_serial = (uint32_t)info.dwVolumeSerialNumber;
    *file_index = (((uint64_t)info.nFileIndexHigh) << 32) | (uint64_t)info.nFileIndexLow;
    return 0;
}
#else
// Nothing on other platforms; the declaration keeps the file from being empty.
typedef int c_windows_system_is_empty_here;
#endif
