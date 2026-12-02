// SPDX-License-Identifier: GPL-3.0-or-later
#include "CPulseFilesRemove.h"
#include <dlfcn.h>
#include <errno.h>
#include <removefile.h>

int pulsefiles_remove_tree_at(int directory_fd, const char *name) {
    // Some compatibility runtimes omit removefileat. Keep deletion relative
    // to the validated directory or report that the operation is unsupported.
    typedef int (*remove_at_fn)(int, const char *, removefile_state_t, removefile_flags_t);
    remove_at_fn remove_at = (remove_at_fn)dlsym(RTLD_DEFAULT, "removefileat");
    if (remove_at == NULL) {
        errno = ENOTSUP;
        return -1;
    }
    return remove_at(directory_fd, name, NULL, REMOVEFILE_RECURSIVE);
}
