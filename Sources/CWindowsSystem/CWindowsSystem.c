// SPDX-License-Identifier: MIT
#if defined(_WIN32)
#define COBJMACROS
#include <windows.h>
#include <objbase.h>
#include <shobjidl.h>
#include <shellapi.h>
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

/// Allocates `path:name` in UTF-16; caller frees. Returns NULL on allocation or overflow failure.
static wchar_t *stream_path(const uint16_t *path, const uint16_t *name) {
    if (path == NULL || name == NULL) return NULL;
    size_t path_length = wcslen((const wchar_t *)path);
    size_t name_length = wcslen((const wchar_t *)name);
    if (path_length > (SIZE_MAX / sizeof(wchar_t)) - name_length - 2) return NULL;
    wchar_t *whole = calloc(path_length + 1 + name_length + 1, sizeof(wchar_t));
    if (whole == NULL) return NULL;
    memcpy(whole, path, path_length * sizeof(wchar_t));
    whole[path_length] = L':';
    memcpy(whole + path_length + 1, name, name_length * sizeof(wchar_t));
    return whole;
}

/// Opens `path` without following reparse points and verifies it is not a symlink or junction.
static HANDLE open_verified_base(const uint16_t *path) {
    if (path == NULL) return INVALID_HANDLE_VALUE;
    HANDLE base = CreateFileW(
        (const wchar_t *)path,
        0,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL,
        OPEN_EXISTING,
        FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
        NULL
    );
    if (base == INVALID_HANDLE_VALUE) return INVALID_HANDLE_VALUE;
    BY_HANDLE_FILE_INFORMATION info;
    if (!GetFileInformationByHandle(base, &info) || (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
        CloseHandle(base);
        return INVALID_HANDLE_VALUE;
    }
    return base;
}

int32_t windows_write_stream(const uint16_t *path, const uint16_t *name, const void *bytes, uint32_t count) {
    HANDLE base = open_verified_base(path);
    if (base == INVALID_HANDLE_VALUE) return WINDOWS_SYSTEM_FAILED;
    wchar_t *whole = stream_path(path, name);
    if (whole == NULL) {
        CloseHandle(base);
        return WINDOWS_SYSTEM_FAILED;
    }
    HANDLE stream = CreateFileW(
        whole,
        GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL,
        CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL | FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
        NULL
    );
    DWORD open_error = stream == INVALID_HANDLE_VALUE ? GetLastError() : ERROR_SUCCESS;
    free(whole);
    CloseHandle(base);
    if (stream == INVALID_HANDLE_VALUE) return status_of(open_error);
    DWORD written = 0;
    BOOL succeeded = count == 0 || WriteFile(stream, bytes, count, &written, NULL);
    DWORD error = succeeded ? ERROR_SUCCESS : GetLastError();
    CloseHandle(stream);
    if (!succeeded) return status_of(error);
    return written == count ? 0 : WINDOWS_SYSTEM_NO_ROOM;
}

int64_t windows_read_stream(const uint16_t *path, const uint16_t *name, void *buffer, uint32_t capacity) {
    HANDLE base = open_verified_base(path);
    if (base == INVALID_HANDLE_VALUE) return -1;
    wchar_t *whole = stream_path(path, name);
    if (whole == NULL) {
        CloseHandle(base);
        return -1;
    }
    HANDLE stream = CreateFileW(
        whole,
        GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL | FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
        NULL
    );
    free(whole);
    CloseHandle(base);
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
    if (FAILED(com)) return WINDOWS_SYSTEM_FAILED;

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
    CoUninitialize();
    return SUCCEEDED(hr) ? 0 : WINDOWS_SYSTEM_FAILED;
}

intptr_t windows_lock_file(const uint16_t *path) {
    HANDLE handle = CreateFileW(
        (const wchar_t *)path,
        GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        NULL,
        OPEN_ALWAYS,
        FILE_ATTRIBUTE_HIDDEN | FILE_FLAG_OPEN_REPARSE_POINT,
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
typedef int c_windows_system_is_empty_here;
#endif
