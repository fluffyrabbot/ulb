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
#include <io.h>
#include <fcntl.h>
#include <wctype.h>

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

// Pin each ancestor until the leaf operation finishes. Denying write and
// delete sharing prevents an ancestor from becoming a junction or being renamed.
typedef struct {
    HANDLE *handles;
    size_t count;
} ancestor_handles;

static void release_ancestors(ancestor_handles *parents) {
    while (parents->count) CloseHandle(parents->handles[--parents->count]);
    free(parents->handles);
}

static BOOL pin_directories(const uint16_t *path, ancestor_handles *parents, BOOL create) {
    const wchar_t *source = (const wchar_t *)path;
    if (!source || !iswalpha(source[0]) || source[1] != L':' || source[2] != L'\\') {
        SetLastError(ERROR_INVALID_NAME);
        return FALSE;
    }
    wchar_t *copy = _wcsdup(source);
    if (!copy) return FALSE;
    size_t length = wcslen(copy);
    parents->handles = calloc(length, sizeof(HANDLE));
    if (!parents->handles) { free(copy); return FALSE; }
    BOOL valid = TRUE;
    DWORD failure = ERROR_INVALID_NAME;
    wchar_t *component = copy + 3;
    for (wchar_t *end = component; valid; ++end) {
        if (*end != L'\\' && *end != 0) continue;
        wchar_t separator = *end;
        *end = 0;
        if (wcscmp(component, L".") == 0 || wcscmp(component, L"..") == 0 || wcspbrk(component, L":/")) valid = FALSE;
        if (!valid || !separator) break;
        if (create && GetFileAttributesW(copy) == INVALID_FILE_ATTRIBUTES && !CreateDirectoryW(copy, NULL) && GetLastError() != ERROR_ALREADY_EXISTS) {
            valid = FALSE;
            failure = GetLastError();
            break;
        }
        HANDLE directory = CreateFileW(copy, FILE_READ_ATTRIBUTES, FILE_SHARE_READ, NULL, OPEN_EXISTING,
            FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
        BY_HANDLE_FILE_INFORMATION info;
        valid = directory != INVALID_HANDLE_VALUE && GetFileInformationByHandle(directory, &info)
            && (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) == FILE_ATTRIBUTE_DIRECTORY;
        if (directory == INVALID_HANDLE_VALUE) failure = GetLastError();
        if (directory != INVALID_HANDLE_VALUE) parents->handles[parents->count++] = directory;
        *end = separator;
        component = end + 1;
    }
    free(copy);
    if (!valid) {
        release_ancestors(parents);
        SetLastError(failure);
    }
    return valid;
}

static BOOL pin_ancestors(const uint16_t *path, ancestor_handles *parents) {
    return pin_directories(path, parents, FALSE);
}

int32_t windows_remove_file(const uint16_t *path) {
    ancestor_handles parents = {0};
    if (!pin_ancestors(path, &parents)) return 0;
    BOOL removed = DeleteFileW((const wchar_t *)path);
    release_ancestors(&parents);
    return removed;
}

void windows_remove_empty_directory(const uint16_t *path) {
    ancestor_handles parents = {0};
    if (!pin_ancestors(path, &parents)) return;
    RemoveDirectoryW((const wchar_t *)path);
    release_ancestors(&parents);
}

int32_t windows_open_regular_file(const uint16_t *path) {
    ancestor_handles parents = {0};
    if (!pin_ancestors(path, &parents)) {
        DWORD error = GetLastError();
        return (error == ERROR_PATH_NOT_FOUND || error == ERROR_FILE_NOT_FOUND) ? -2 : -1;
    }
    HANDLE handle = CreateFileW((const wchar_t *)path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
        OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    DWORD error = handle == INVALID_HANDLE_VALUE ? GetLastError() : ERROR_SUCCESS;
    release_ancestors(&parents);
    if (handle == INVALID_HANDLE_VALUE) return (error == ERROR_PATH_NOT_FOUND || error == ERROR_FILE_NOT_FOUND) ? -2 : -1;
    BY_HANDLE_FILE_INFORMATION info;
    if (GetFileType(handle) == FILE_TYPE_DISK && GetFileInformationByHandle(handle, &info)
        && !(info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) {
        int descriptor = _open_osfhandle((intptr_t)handle, _O_RDONLY | _O_BINARY | _O_NOINHERIT);
        if (descriptor >= 0) return descriptor;
    }
    CloseHandle(handle);
    return -1;
}

int32_t windows_ensure_directory(const uint16_t *path, int32_t create) {
    ancestor_handles parents = {0};
    if (!pin_directories(path, &parents, create)) return 0;
    if (create && GetFileAttributesW((const wchar_t *)path) == INVALID_FILE_ATTRIBUTES &&
        !CreateDirectoryW((const wchar_t *)path, NULL) && GetLastError() != ERROR_ALREADY_EXISTS) {
        release_ancestors(&parents);
        return 0;
    }
    DWORD attributes = GetFileAttributesW((const wchar_t *)path);
    release_ancestors(&parents);
    return attributes != INVALID_FILE_ATTRIBUTES &&
        (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) == FILE_ATTRIBUTE_DIRECTORY;
}

/// Allocates `path:name` in UTF-16; caller frees. Returns NULL on allocation or overflow failure.
static wchar_t *stream_path(const uint16_t *path, const uint16_t *name) {
    if (path == NULL || name == NULL || !*name || wcspbrk((const wchar_t *)name, L":/\\")) return NULL;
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
        FILE_SHARE_READ | FILE_SHARE_WRITE,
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
    ancestor_handles parents = {0};
    if (!pin_ancestors(path, &parents)) return WINDOWS_SYSTEM_FAILED;
    HANDLE base = open_verified_base(path);
    if (base == INVALID_HANDLE_VALUE) { release_ancestors(&parents); return WINDOWS_SYSTEM_FAILED; }
    wchar_t *whole = stream_path(path, name);
    if (whole == NULL) {
        CloseHandle(base);
        release_ancestors(&parents);
        return WINDOWS_SYSTEM_FAILED;
    }
    HANDLE stream = CreateFileW(
        whole,
        GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        NULL,
        CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL | FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
        NULL
    );
    DWORD open_error = stream == INVALID_HANDLE_VALUE ? GetLastError() : ERROR_SUCCESS;
    free(whole);
    CloseHandle(base);
    release_ancestors(&parents);
    if (stream == INVALID_HANDLE_VALUE) return status_of(open_error);
    DWORD written = 0;
    BOOL succeeded = count == 0 || WriteFile(stream, bytes, count, &written, NULL);
    DWORD error = succeeded ? ERROR_SUCCESS : GetLastError();
    CloseHandle(stream);
    if (!succeeded) return status_of(error);
    return written == count ? 0 : WINDOWS_SYSTEM_NO_ROOM;
}

int64_t windows_read_stream(const uint16_t *path, const uint16_t *name, void *buffer, uint32_t capacity) {
    ancestor_handles parents = {0};
    if (!pin_ancestors(path, &parents)) return -1;
    HANDLE base = open_verified_base(path);
    if (base == INVALID_HANDLE_VALUE) { release_ancestors(&parents); return -1; }
    wchar_t *whole = stream_path(path, name);
    if (whole == NULL) {
        CloseHandle(base);
        release_ancestors(&parents);
        return -1;
    }
    HANDLE stream = CreateFileW(
        whole,
        GENERIC_READ,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        NULL,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL | FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
        NULL
    );
    free(whole);
    CloseHandle(base);
    release_ancestors(&parents);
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

int32_t windows_copy_regular_file(const uint16_t *source, const uint16_t *destination) {
    ancestor_handles from = {0}, to = {0};
    if (!pin_ancestors(source, &from)) return WINDOWS_SYSTEM_FAILED;
    if (!pin_ancestors(destination, &to)) {
        release_ancestors(&from);
        return WINDOWS_SYSTEM_FAILED;
    }
    HANDLE input = CreateFileW((const wchar_t *)source, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
        FILE_FLAG_OPEN_REPARSE_POINT, NULL);
    int32_t result = WINDOWS_SYSTEM_FAILED;
    if (input != INVALID_HANDLE_VALUE) {
        BY_HANDLE_FILE_INFORMATION info;
        if (GetFileType(input) == FILE_TYPE_DISK && GetFileInformationByHandle(input, &info)
            && !(info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) {
            result = CopyFileW((const wchar_t *)source, (const wchar_t *)destination, TRUE) ? 0 : status_of(GetLastError());
        }
        CloseHandle(input);
    }
    release_ancestors(&to);
    release_ancestors(&from);
    return result;
}

int32_t windows_rename_without_replacing(const uint16_t *source, const uint16_t *destination) {
    ancestor_handles from = {0}, to = {0};
    if (!pin_ancestors(source, &from)) return WINDOWS_SYSTEM_FAILED;
    if (!pin_ancestors(destination, &to)) { release_ancestors(&from); return WINDOWS_SYSTEM_FAILED; }
    int32_t result = MoveFileExW((const wchar_t *)source, (const wchar_t *)destination, 0) ? 0 : status_of(GetLastError());
    release_ancestors(&to);
    release_ancestors(&from);
    return result;
}

int32_t windows_entry_kind(const uint16_t *path) {
    DWORD attributes = GetFileAttributesW((const wchar_t *)path);
    if (attributes == INVALID_FILE_ATTRIBUTES) return WINDOWS_SYSTEM_ENTRY_ABSENT;
    if (attributes & (FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_REPARSE_POINT)) return WINDOWS_SYSTEM_ENTRY_HIDDEN;
    return attributes & FILE_ATTRIBUTE_DIRECTORY ? WINDOWS_SYSTEM_ENTRY_FOLDER : WINDOWS_SYSTEM_ENTRY_FILE;
}

typedef struct {
    const uint16_t *path;
    int32_t result;
} recycle_request;

static int32_t move_to_recycle_bin_on_sta(const uint16_t *path) {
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
    return SUCCEEDED(hr) ? 0 : WINDOWS_SYSTEM_FAILED;
}

static DWORD WINAPI recycle_sta_thread(LPVOID parameter) {
    recycle_request *request = (recycle_request *)parameter;
    HRESULT com = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    if (FAILED(com)) {
        request->result = WINDOWS_SYSTEM_FAILED;
        return 0;
    }
    request->result = move_to_recycle_bin_on_sta(request->path);
    CoUninitialize();
    return 0;
}

int32_t windows_move_to_recycle_bin(const uint16_t *path) {
    HRESULT com = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    if (SUCCEEDED(com)) {
        int32_t result = move_to_recycle_bin_on_sta(path);
        CoUninitialize();
        return result;
    }
    if (com != RPC_E_CHANGED_MODE) {
        return WINDOWS_SYSTEM_FAILED;
    }
    // Swift concurrency workers run on Win32 threadpool threads already in MTA;
    // IFileOperation requires an STA apartment, so hop to a dedicated STA thread.
    recycle_request request = { .path = path, .result = WINDOWS_SYSTEM_FAILED };
    HANDLE thread = CreateThread(NULL, 0, recycle_sta_thread, &request, 0, NULL);
    if (thread == NULL) {
        return WINDOWS_SYSTEM_FAILED;
    }
    DWORD wait = WaitForSingleObject(thread, INFINITE);
    CloseHandle(thread);
    return wait == WAIT_OBJECT_0 ? request.result : WINDOWS_SYSTEM_FAILED;
}

intptr_t windows_lock_file(const uint16_t *path) {
    ancestor_handles parents = {0};
    if (!pin_ancestors(path, &parents)) return 0;
    HANDLE handle = CreateFileW(
        (const wchar_t *)path,
        GENERIC_READ | GENERIC_WRITE,
        FILE_SHARE_READ | FILE_SHARE_WRITE,
        NULL,
        OPEN_ALWAYS,
        FILE_ATTRIBUTE_HIDDEN | FILE_FLAG_OPEN_REPARSE_POINT,
        NULL
    );
    release_ancestors(&parents);
    if (handle == INVALID_HANDLE_VALUE) return 0;
    BY_HANDLE_FILE_INFORMATION info;
    if (!GetFileInformationByHandle(handle, &info) || info.nNumberOfLinks != 1 || GetFileType(handle) != FILE_TYPE_DISK ||
        (info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT))) {
        CloseHandle(handle);
        return 0;
    }
    OVERLAPPED overlapped;
    memset(&overlapped, 0, sizeof(overlapped));
    ULONGLONG start = GetTickCount64();
    while (!LockFileEx(handle, LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY, 0, MAXDWORD, MAXDWORD, &overlapped)) {
        if (GetLastError() != ERROR_LOCK_VIOLATION || GetTickCount64() - start >= 10000) {
            CloseHandle(handle);
            return 0;
        }
        Sleep(10);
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
    HANDLE handle = open_verified_base(path);
    if (handle == INVALID_HANDLE_VALUE) return WINDOWS_SYSTEM_FAILED;
    BY_HANDLE_FILE_INFORMATION info;
    BOOL ok = GetFileInformationByHandle(handle, &info);
    CloseHandle(handle);
    if (!ok) return WINDOWS_SYSTEM_FAILED;
    *volume_serial = (uint32_t)info.dwVolumeSerialNumber;
    *file_index = (((uint64_t)info.nFileIndexHigh) << 32) | (uint64_t)info.nFileIndexLow;
    return 0;
}

// Convert Windows 100 ns ticks to nanoseconds relative to the Unix epoch.
// Unsigned arithmetic gives the same wrapping behavior as the POSIX fingerprint.
static int64_t file_time_ns(LARGE_INTEGER time) {
    return (int64_t)(((uint64_t)time.QuadPart - UINT64_C(116444736000000000)) * 100);
}

int32_t windows_file_fingerprint(const uint16_t *path, windows_file_fingerprint_info *result) {
    if (path == NULL || result == NULL) return WINDOWS_SYSTEM_FAILED;
    HANDLE handle = CreateFileW(
        (const wchar_t *)path, FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
        FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL
    );
    if (handle == INVALID_HANDLE_VALUE) return WINDOWS_SYSTEM_FAILED;
    BY_HANDLE_FILE_INFORMATION identity;
    FILE_BASIC_INFO basic;
    BOOL ok = GetFileInformationByHandle(handle, &identity)
        && GetFileInformationByHandleEx(handle, FileBasicInfo, &basic, sizeof(basic));
    DWORD attrs = basic.FileAttributes | identity.dwFileAttributes;
    // Detect Windows Cloud Files / OneDrive offline placeholders (which carry reparse points
    // alongside OFFLINE / RECALL_ON_DATA_ACCESS / RECALL_ON_OPEN) while still rejecting
    // symlinks and junction mount points.
    BOOL is_cloud_offline = (attrs & (FILE_ATTRIBUTE_OFFLINE | 0x00400000u | 0x00040000u)) != 0;
    BOOL is_reparse = (attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
    if (ok && is_reparse) {
        FILE_ATTRIBUTE_TAG_INFO tag_info;
        if (!GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &tag_info, sizeof(tag_info))) {
            ok = FALSE;
        } else if (tag_info.ReparseTag == IO_REPARSE_TAG_SYMLINK || tag_info.ReparseTag == IO_REPARSE_TAG_MOUNT_POINT) {
            ok = FALSE;
        } else if (!is_cloud_offline) {
            ok = FALSE;
        }
    }
    CloseHandle(handle);
    if (!ok) return WINDOWS_SYSTEM_FAILED;
    result->volume_serial = identity.dwVolumeSerialNumber;
    result->file_index = ((uint64_t)identity.nFileIndexHigh << 32) | identity.nFileIndexLow;
    result->file_size = (int64_t)(((uint64_t)identity.nFileSizeHigh << 32) | identity.nFileSizeLow);
    result->last_write_ns = file_time_ns(basic.LastWriteTime);
    result->change_ns = file_time_ns(basic.ChangeTime);
    result->is_directory = (basic.FileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
    result->is_hidden = (basic.FileAttributes & FILE_ATTRIBUTE_HIDDEN) != 0;
    result->is_offline = is_cloud_offline ? 1 : 0;
    return 0;
}
#else
typedef int c_windows_system_is_empty_here;
#endif
