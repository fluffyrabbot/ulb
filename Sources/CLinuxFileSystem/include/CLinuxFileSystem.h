// SPDX-License-Identifier: MIT
// The file system calls of Linux that the Swift module of its C library leaves out:
// those that read and write extended attributes, the rename that never replaces, and
// the request that makes two files share storage.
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

/// Makes the empty open file `destination` hold what the open file `source` holds by
/// sharing its storage, which Btrfs, XFS and a few other file systems can do. Returns 0
/// when it did; otherwise -1 with `errno` set, `EOPNOTSUPP` or `EXDEV` where the file
/// system cannot, and `destination` is left as it was.
int linux_share_file_storage(int destination, int source);
#endif

#endif
