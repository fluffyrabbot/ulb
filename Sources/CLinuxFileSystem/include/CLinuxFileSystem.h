// SPDX-License-Identifier: MIT
// The file system calls of Linux that the Swift module of its C library leaves out:
// those that read and write extended attributes, and the rename that never replaces.
// Empty on every other platform.
#ifndef C_LINUX_FILE_SYSTEM_H
#define C_LINUX_FILE_SYSTEM_H

#if defined(__linux__)
#include <sys/types.h>
#include <sys/xattr.h>

/// Renames `source` to `destination` in one step, unless something is already at
/// `destination`: then nothing moves, -1 is returned and `errno` is `EEXIST`.
/// Returns 0 when the rename was made.
int linux_rename_without_replacing(int source_parent, const char *source, int destination_parent, const char *destination);
#endif

#endif
