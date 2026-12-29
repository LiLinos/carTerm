// carTerm: programs that outlive the app (technical-design.md §20.2). GPL-3.0-or-later.
#ifndef CARTERM_KEEPER_H
#define CARTERM_KEEPER_H

#include "carterm_line.h"

#include <stdint.h>
#include <sys/types.h>

/// One message between carTerm and its keeper, either way; descriptors travel beside it. An
/// old keeper talks to a new carTerm: this never changes.
///   to the keeper:   K keep `id` with its descriptors (in place of those it had)
///                    D drop `id`    T hand everything out    Q close everything and end
///   from the keeper: H hello (`count`: version)    B another carTerm is connected
///                    E one kept entry, with its descriptors    N that was all (`count` entries)
struct carterm_keep_message {
    char what;
    char reserved[3];
    uint32_t count;
    unsigned char id[16];
};

/// The terminal's master side, and shared memory with what it showed (optional).
#define CARTERM_KEEP_FDS CARTERM_LINE_FDS

/// 0, or -1 with errno set.
int carterm_keep_send(int socket, const struct carterm_keep_message *m, const int *fds, int nfds);
/// 1, 0 at the end of the stream, or -1 with errno set. `fds` has room for CARTERM_KEEP_FDS;
/// they are closed on exec.
int carterm_keep_receive(int socket, struct carterm_keep_message *m, int *fds, int *nfds);

/// Listens on a new Unix socket (0600) at `path`: the descriptor, or -1.
int carterm_keep_listen(const char *path);
/// Connects to `path`: the descriptor, or -1. Reads and writes on it give up after 2 s.
int carterm_keep_connect(const char *path);

/// Starts `program` (the keeper, or the service of §23.8) in a session of its own with
/// `listener` as its descriptor 3 and nothing else of ours. 0, or an errno value.
int carterm_keeper_start(const char *program, int listener, pid_t *pid);

/// The keeper: holds what it is given until it is told to end, or there is nothing left and
/// nobody connected. One carTerm at a time.
void carterm_keeper_serve(int listener);

/// Shared memory without a name, `size` bytes, readable and writable: the descriptor, or -1.
int carterm_shared_memory(size_t size);

/// The process that leads the session of the terminal behind `master_fd`, or -1.
pid_t carterm_pty_session(int master_fd);

#endif
