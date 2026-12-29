// carTerm: bytes with descriptors beside them over a Unix socket: to the keeper (§20.2) and to
// the service (§23.8). GPL-3.0-or-later.
#ifndef CARTERM_LINE_H
#define CARTERM_LINE_H

#include <sys/types.h>

/// The most descriptors that go with one message.
#define CARTERM_LINE_FDS 2

/// Sends all `size` bytes, `fds` with the first of them. 0, or -1 with errno set.
int carterm_line_send(int socket, const void *bytes, size_t size, const int *fds, int nfds);
/// What has come, up to `size` bytes, waiting for some: how many, 0 at the end, or -1 with errno
/// set. `fds` has room for CARTERM_LINE_FDS; they are closed on exec.
ssize_t carterm_line_receive(int socket, void *bytes, size_t size, int *fds, int *nfds);

#endif
