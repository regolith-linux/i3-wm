/*
 * vim:ts=4:sw=4:expandtab
 *
 * i3 - an improved dynamic tiling window manager
 * © 2009 Michael Stapelberg and contributors (see also: LICENSE)
 *
 * load_layout.c: Restore (parts of) the layout, for example after an inplace
 *                restart.
 *
 */
#pragma once

#include <config.h>

typedef enum {
    // We could not determine the content of the JSON file. This typically
    // means it’s unreadable or contains garbage.
    JSON_CONTENT_UNKNOWN = 0,

    // The JSON file contains a “normal” container, i.e. a container to be
    // appended to an existing workspace (or split container!).
    JSON_CONTENT_CON = 1,

    // The JSON file contains a workspace container, which needs to be appended
    // to the output (next to the other workspaces) with special care to avoid
    // naming conflicts and ensuring that the workspace _has_ a name.
    JSON_CONTENT_WORKSPACE = 2,
} json_content_t;

/**
 * Checks the structure of a layout file for append_layout before any part of
 * it is attached to the tree, and determines whether it contains workspaces
 * or regular containers. Returns JSON_CONTENT_UNKNOWN and sets *errormsg if
 * the file must not be loaded:
 * • a node has a type other than con, floating_con or workspace,
 * • a workspace node is not a top-level value,
 * • the top-level values mix workspaces with other nodes,
 * • a node other than a workspace has floating_nodes,
 * • a floating_con is neither a top-level value nor in floating_nodes,
 * • nodes, floating_nodes or swallows hold something other than a list,
 * • a swallows entry has no usable criterion or an invalid regular expression.
 *
 */
json_content_t json_validate_layout(const char *buf, const size_t len, char **errormsg);

/**
 * Returns true if the provided JSON could be parsed by yajl.
 *
 */
bool json_validate(const char *buf, const size_t len);

void tree_append_json(Con *con, const char *buf, const size_t len, char **errormsg);
