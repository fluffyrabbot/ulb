// The calls of Windows the core and the host make, as plain functions over plain
// types, since Windows' own declarations are awkward to use from Swift.
// Empty on every other platform.
#ifndef C_WINDOWS_SYSTEM_H
#define C_WINDOWS_SYSTEM_H

#if defined(_WIN32)
#include <stdint.h>

// Every path, name and key is UTF-16 ending with a zero, as Windows takes them, and
// every path is whole: from its drive, with backslashes.
//
// A function that returns a status returns 0 when it did what it says, else one of:

/// Something is already where the result was to go.
#define WINDOWS_SYSTEM_EXISTS 1
/// The file system has no such thing: named streams are NTFS's alone.
#define WINDOWS_SYSTEM_UNSUPPORTED 2
/// The disk is full.
#define WINDOWS_SYSTEM_NO_ROOM 3
/// Any other failure.
#define WINDOWS_SYSTEM_FAILED 4

/// Writes `count` bytes as the stream `name` of the file or folder at `path`,
/// replacing what the stream held. The file must exist: none is made.
int32_t windows_write_stream(const uint16_t *path, const uint16_t *name, const void *bytes, uint32_t count);

/// Reads up to `capacity` bytes of the stream `name` of the file or folder at `path`
/// into `buffer`, and returns how many bytes the stream holds, or -1 when the file has
/// no such stream. With no buffer nothing is read, and the size alone is returned.
int64_t windows_read_stream(const uint16_t *path, const uint16_t *name, void *buffer, uint32_t capacity);

/// Renames `source` to `destination` in one step, unless something is already at
/// `destination`: then nothing moves and the status is `WINDOWS_SYSTEM_EXISTS`.
int32_t windows_rename_without_replacing(const uint16_t *source, const uint16_t *destination);

/// What is at `path`: one of the kinds below. Something Windows hides is hidden,
/// whether a file or a folder, and something that cannot be looked at is absent.
#define WINDOWS_SYSTEM_ENTRY_ABSENT 0
#define WINDOWS_SYSTEM_ENTRY_FILE 1
#define WINDOWS_SYSTEM_ENTRY_FOLDER 2
#define WINDOWS_SYSTEM_ENTRY_HIDDEN 3
int32_t windows_entry_kind(const uint16_t *path);

/// Moves the file or folder at `path` to the Recycle Bin, asking and showing nothing.
int32_t windows_move_to_recycle_bin(const uint16_t *path);

/// Gives the key `key` under the signed-in person's registry keys the unnamed value
/// `value`, a string, making the key and those above it as needed.
int32_t windows_set_registry_value(const uint16_t *key, const uint16_t *value);

/// Reads the unnamed string value of `key` under HKEY_CURRENT_USER into `buffer`, which
/// holds `capacity` UTF-16 code units. Returns the length in UTF-16 code units excluding
/// the terminating NUL, or 0 if the key/value is absent, non-string, or truncated.
uint32_t windows_get_registry_value(const uint16_t *key, uint16_t *buffer, uint32_t capacity);

/// Writes into `buffer`, which holds `capacity` characters, the path of the executable
/// of the process that started this one, and returns its length, or 0 when it cannot be
/// found. A command interpreter between the two is passed over: a browser starts a
/// host through one.
uint32_t windows_parent_executable(uint16_t *buffer, uint32_t capacity);

/// Acquires an exclusive advisory lock on `path` (creating the file if absent) and
/// returns an opaque lock handle, or 0 on failure.
intptr_t windows_lock_file(const uint16_t *path);

/// Releases and closes a handle returned by `windows_lock_file`.
void windows_unlock_file(intptr_t handle);

/// Reads the volume serial number and unique 64-bit file index of `path` using
/// `GetFileInformationByHandle`. Returns 0 on success.
int32_t windows_file_identity(const uint16_t *path, uint32_t *volume_serial, uint64_t *file_index);
#endif

#endif
