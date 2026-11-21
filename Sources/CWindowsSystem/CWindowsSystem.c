#if defined(_WIN32)
#include <windows.h>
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
    // The shell takes a list of paths, each ending with a zero, and the list with another.
    size_t length = wcslen((const wchar_t *)path);
    wchar_t *list = calloc(length + 2, sizeof(wchar_t));
    if (list == NULL) return WINDOWS_SYSTEM_FAILED;
    memcpy(list, path, length * sizeof(wchar_t));
    SHFILEOPSTRUCTW operation;
    memset(&operation, 0, sizeof(operation));
    operation.wFunc = FO_DELETE;
    operation.pFrom = list;
    operation.fFlags = FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI;
    int failure = SHFileOperationW(&operation);
    free(list);
    return failure == 0 && !operation.fAnyOperationsAborted ? 0 : WINDOWS_SYSTEM_FAILED;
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

/// The process that started `process`, or 0 when it cannot be found.
static DWORD parent_of(DWORD process) {
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return 0;
    PROCESSENTRY32W entry;
    entry.dwSize = sizeof(entry);
    DWORD parent = 0;
    if (Process32FirstW(snapshot, &entry)) {
        do {
            if (entry.th32ProcessID == process) {
                parent = entry.th32ParentProcessID;
                break;
            }
        } while (Process32NextW(snapshot, &entry));
    }
    CloseHandle(snapshot);
    return parent;
}

uint32_t windows_parent_executable(uint16_t *buffer, uint32_t capacity) {
    DWORD process = GetCurrentProcessId();
    for (int step = 0; step < 3; step++) {
        DWORD parent = parent_of(process);
        if (parent == 0) return 0;
        HANDLE handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, parent);
        if (handle == NULL) return 0;
        DWORD length = capacity;
        BOOL succeeded = QueryFullProcessImageNameW(handle, 0, (wchar_t *)buffer, &length);
        CloseHandle(handle);
        if (!succeeded) return 0;
        const wchar_t *name = wcsrchr((const wchar_t *)buffer, L'\\');
        name = name == NULL ? (const wchar_t *)buffer : name + 1;
        if (_wcsicmp(name, L"cmd.exe") != 0) return length;
        process = parent;
    }
    return 0;
}
#else
// Nothing on other platforms; the declaration keeps the file from being empty.
typedef int c_windows_system_is_empty_here;
#endif
