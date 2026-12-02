// SPDX-License-Identifier: MIT
#if defined(__linux__)
#define _GNU_SOURCE
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/syscall.h>
#include <unistd.h>

#include "CLinuxFileSystem.h"

// The flag of the `renameat2` system call that makes it fail rather than replace.
#ifndef RENAME_NOREPLACE
#define RENAME_NOREPLACE 1U
#endif

// The request that makes one file share another's storage, where no header gives it.
#ifndef FICLONE
#define FICLONE _IOW(0x94, 9, int)
#endif

int linux_share_file_storage(int destination, int source) {
    return ioctl(destination, FICLONE, source);
}

int linux_rename_without_replacing(int source_parent, const char *source, int destination_parent, const char *destination) {
    // The system call itself: not every C library has a function for it.
    return (int)syscall(SYS_renameat2, source_parent, source, destination_parent, destination, (unsigned int)RENAME_NOREPLACE);
}
#else
// Nothing on other platforms; the declaration keeps the file from being empty.
typedef int c_linux_file_system_is_empty_here;
#endif
