// SPDX-License-Identifier: GPL-3.0-or-later
#include "CPulseFilesRemove.h"
#include <stddef.h>
#include <removefile.h>

int pulsefiles_remove_tree_at(int directory_fd, const char *name) {
    return removefileat(directory_fd, name, NULL, REMOVEFILE_RECURSIVE);
}
