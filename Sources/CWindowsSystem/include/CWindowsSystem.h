// SPDX-License-Identifier: MIT
// File-system primitives for LikeButtonCore on Windows: NTFS alternate data streams,
// non-replacing rename, directory entry inspection, Recycle Bin deletion, advisory
// locking, and file identity. Empty on every other platform.
#ifndef C_WINDOWS_SYSTEM_H
#define C_WINDOWS_SYSTEM_H

#if defined(_WIN32)
#include <stdint.h>

// Every path and stream name is NUL-terminated UTF-16 using full drive paths.
// Status-returning functions return 0 on success, or one of:

/// Destination already exists.
#define WINDOWS_SYSTEM_EXISTS 1
/// Alternate data streams are unsupported on the target file system.
#define WINDOWS_SYSTEM_UNSUPPORTED 2
/// Disk or stream space is exhausted.
#define WINDOWS_SYSTEM_NO_ROOM 3
/// Any other failure.
#define WINDOWS_SYSTEM_FAILED 4

int32_t windows_remove_file(const uint16_t *path);
void windows_remove_empty_directory(const uint16_t *path);
int32_t windows_ensure_directory(const uint16_t *path, int32_t create);
int32_t windows_open_regular_file(const uint16_t *path);

/// Writes `count` bytes as the alternate data stream `name` of the existing file or
/// directory at `path` without following reparse points.
int32_t windows_write_stream(const uint16_t *path, const uint16_t *name, const void *bytes, uint32_t count);

/// Reads up to `capacity` bytes of the alternate data stream `name` of `path` into
/// `buffer`, returning the stream byte length, or -1 if absent or a reparse point.
int64_t windows_read_stream(const uint16_t *path, const uint16_t *name, void *buffer, uint32_t capacity);

/// Copies a regular file and its alternate streams to a new file.
int32_t windows_copy_regular_file(const uint16_t *source, const uint16_t *destination);

/// Atomically renames `source` to `destination` unless `destination` already exists.
int32_t windows_rename_without_replacing(const uint16_t *source, const uint16_t *destination);

#define WINDOWS_SYSTEM_ENTRY_ABSENT 0
#define WINDOWS_SYSTEM_ENTRY_FILE 1
#define WINDOWS_SYSTEM_ENTRY_FOLDER 2
#define WINDOWS_SYSTEM_ENTRY_HIDDEN 3
int32_t windows_entry_kind(const uint16_t *path);

/// Moves the file or directory at `path` to the Recycle Bin silently.
int32_t windows_move_to_recycle_bin(const uint16_t *path);

/// Acquires an exclusive advisory lock on `path` (creating the file if absent) and
/// returns an opaque lock handle, or 0 on failure.
intptr_t windows_lock_file(const uint16_t *path);

/// Releases and closes a handle returned by `windows_lock_file`.
void windows_unlock_file(intptr_t handle);

/// Reads the volume serial number and unique 64-bit file index of `path` using
/// `GetFileInformationByHandle`. Returns 0 on success.
int32_t windows_file_identity(const uint16_t *path, uint32_t *volume_serial, uint64_t *file_index);

typedef struct {
    uint32_t volume_serial;
    uint64_t file_index;
    int64_t file_size;
    int64_t last_write_ns;
    int64_t change_ns;
    int32_t is_directory;
    int32_t is_hidden;
    int32_t is_offline;
} windows_file_fingerprint_info;

/// Reads metadata without opening file contents or following a reparse point.
int32_t windows_file_fingerprint(const uint16_t *path, windows_file_fingerprint_info *result);
#endif

#endif
