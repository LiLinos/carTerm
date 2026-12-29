// carTerm: descriptors over a Unix socket. GPL-3.0-or-later.
#include "carterm_line.h"

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <unistd.h>

int carterm_line_send(int socket, const void *bytes, size_t size, const int *fds, int nfds) {
    union { struct cmsghdr align; char space[CMSG_SPACE(sizeof(int) * CARTERM_LINE_FDS)]; } control;
    struct iovec io = {(void *)bytes, size};
    struct msghdr h = {.msg_iov = &io, .msg_iovlen = 1};
    if (nfds > CARTERM_LINE_FDS) { errno = EINVAL; return -1; }
    if (nfds > 0) {
        memset(&control, 0, sizeof control);
        h.msg_control = control.space;
        h.msg_controllen = CMSG_SPACE(sizeof(int) * (size_t)nfds);
        struct cmsghdr *c = CMSG_FIRSTHDR(&h);
        c->cmsg_level = SOL_SOCKET;
        c->cmsg_type = SCM_RIGHTS;
        c->cmsg_len = CMSG_LEN(sizeof(int) * (size_t)nfds);
        memcpy(CMSG_DATA(c), fds, sizeof(int) * (size_t)nfds);
    }
    ssize_t n;
    while ((n = sendmsg(socket, &h, 0)) < 0 && errno == EINTR) {}
    if (n < 0) return -1;
    // The descriptors went with the first byte; the rest, should the buffer have been full.
    for (size_t sent = (size_t)n; sent < size;) {
        n = write(socket, (const char *)bytes + sent, size - sent);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return -1;
        sent += (size_t)n;
    }
    return 0;
}

ssize_t carterm_line_receive(int socket, void *bytes, size_t size, int *fds, int *nfds) {
    union { struct cmsghdr align; char space[CMSG_SPACE(sizeof(int) * CARTERM_LINE_FDS)]; } control;
    struct iovec io = {bytes, size};
    struct msghdr h = {.msg_iov = &io, .msg_iovlen = 1, .msg_control = control.space, .msg_controllen = sizeof control.space};
    *nfds = 0;
    ssize_t n;
    while ((n = recvmsg(socket, &h, 0)) < 0 && errno == EINTR) {}
    if (n <= 0) return n;
    for (struct cmsghdr *c = CMSG_FIRSTHDR(&h); c != NULL; c = CMSG_NXTHDR(&h, c)) {
        if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
        int count = (int)((c->cmsg_len - CMSG_LEN(0)) / sizeof(int));
        for (int i = 0; i < count; i++) {
            int fd;
            memcpy(&fd, CMSG_DATA(c) + sizeof(int) * (size_t)i, sizeof fd);
            (void)fcntl(fd, F_SETFD, FD_CLOEXEC);
            if (*nfds < CARTERM_LINE_FDS) fds[(*nfds)++] = fd; else close(fd);
        }
    }
    return n;
}
