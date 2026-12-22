// carTerm: programs that outlive the app (technical-design.md §20.2). GPL-3.0-or-later.
#include "carterm_keeper.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <termios.h>
#include <unistd.h>

// MARK: Messages

int carterm_keep_send(int socket, const struct carterm_keep_message *m, const int *fds, int nfds) {
    union { struct cmsghdr align; char space[CMSG_SPACE(sizeof(int) * CARTERM_KEEP_FDS)]; } control;
    struct iovec io = {(void *)m, sizeof *m};
    struct msghdr h = {.msg_iov = &io, .msg_iovlen = 1};
    if (nfds > CARTERM_KEEP_FDS) { errno = EINVAL; return -1; }
    if (nfds > 0) {
        memset(&control, 0, sizeof control);
        h.msg_control = control.space;
        h.msg_controllen = (socklen_t)CMSG_SPACE(sizeof(int) * (size_t)nfds);
        struct cmsghdr *c = CMSG_FIRSTHDR(&h);
        c->cmsg_level = SOL_SOCKET;
        c->cmsg_type = SCM_RIGHTS;
        c->cmsg_len = (socklen_t)CMSG_LEN(sizeof(int) * (size_t)nfds);
        memcpy(CMSG_DATA(c), fds, sizeof(int) * (size_t)nfds);
    }
    ssize_t n;
    while ((n = sendmsg(socket, &h, 0)) < 0 && errno == EINTR) {}
    if (n < 0) return -1;
    // The descriptors went with the first byte; the rest, should the buffer have been full.
    for (size_t sent = (size_t)n; sent < sizeof *m;) {
        n = write(socket, (const char *)m + sent, sizeof *m - sent);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return -1;
        sent += (size_t)n;
    }
    return 0;
}

int carterm_keep_receive(int socket, struct carterm_keep_message *m, int *fds, int *nfds) {
    union { struct cmsghdr align; char space[CMSG_SPACE(sizeof(int) * CARTERM_KEEP_FDS)]; } control;
    struct iovec io = {m, sizeof *m};
    struct msghdr h = {.msg_iov = &io, .msg_iovlen = 1, .msg_control = control.space, .msg_controllen = sizeof control.space};
    *nfds = 0;
    ssize_t n;
    while ((n = recvmsg(socket, &h, 0)) < 0 && errno == EINTR) {}
    if (n <= 0) return (int)n;
    for (struct cmsghdr *c = CMSG_FIRSTHDR(&h); c != NULL; c = CMSG_NXTHDR(&h, c)) {
        if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
        int count = (int)((c->cmsg_len - CMSG_LEN(0)) / sizeof(int));
        for (int i = 0; i < count; i++) {
            int fd;
            memcpy(&fd, CMSG_DATA(c) + sizeof(int) * (size_t)i, sizeof fd);
            (void)fcntl(fd, F_SETFD, FD_CLOEXEC);
            if (*nfds < CARTERM_KEEP_FDS) fds[(*nfds)++] = fd; else close(fd);
        }
    }
    for (size_t got = (size_t)n; got < sizeof *m;) {
        n = read(socket, (char *)m + got, sizeof *m - got);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            for (int i = 0; i < *nfds; i++) close(fds[i]);
            *nfds = 0;
            return (int)n;
        }
        got += (size_t)n;
    }
    return 1;
}

static int open_socket(const char *path, struct sockaddr_un *a) {
    memset(a, 0, sizeof *a);
    a->sun_family = AF_UNIX;
    if (strlcpy(a->sun_path, path, sizeof a->sun_path) >= sizeof a->sun_path) { errno = ENAMETOOLONG; return -1; }
    int s = socket(AF_UNIX, SOCK_STREAM, 0);
    if (s < 0) return -1;
    (void)fcntl(s, F_SETFD, FD_CLOEXEC);
    int on = 1;
    (void)setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    return s;
}

static int close_failed(int s) {
    int e = errno;
    close(s);
    errno = e;
    return -1;
}

int carterm_keep_listen(const char *path) {
    struct sockaddr_un a;
    int s = open_socket(path, &a);
    if (s < 0) return -1;
    (void)unlink(path);
    if (bind(s, (struct sockaddr *)&a, sizeof a) != 0 || chmod(path, 0600) != 0 || listen(s, 8) != 0) return close_failed(s);
    return s;
}

int carterm_keep_connect(const char *path) {
    struct sockaddr_un a;
    int s = open_socket(path, &a);
    if (s < 0) return -1;
    struct timeval limit = {2, 0};
    (void)setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit);
    (void)setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof limit);
    return connect(s, (struct sockaddr *)&a, sizeof a) == 0 ? s : close_failed(s);
}

int carterm_keeper_start(const char *program, int listener, pid_t *pid) {
    posix_spawnattr_t attr;
    posix_spawn_file_actions_t files;
    int e = posix_spawnattr_init(&attr);
    if (e != 0) return e;
    if ((e = posix_spawn_file_actions_init(&files)) != 0) { posix_spawnattr_destroy(&attr); return e; }
    sigset_t all, none;
    sigfillset(&all);
    sigemptyset(&none);
    (void)posix_spawnattr_setsigdefault(&attr, &all);
    (void)posix_spawnattr_setsigmask(&attr, &none);
    (void)posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK);
    for (int i = 0; i < 3; i++) (void)posix_spawn_file_actions_addopen(&files, i, "/dev/null", O_RDWR, 0);
    if (listener == 3) (void)posix_spawn_file_actions_addinherit_np(&files, 3);
    else (void)posix_spawn_file_actions_adddup2(&files, listener, 3);
    char *argv[] = {(char *)"carterm-keeper", NULL}, *envp[] = {NULL};
    e = posix_spawn(pid, program, &files, &attr, argv, envp);
    posix_spawn_file_actions_destroy(&files);
    posix_spawnattr_destroy(&attr);
    return e;
}

// MARK: The keeper

struct kept {
    unsigned char id[16];
    int fds[CARTERM_KEEP_FDS];
    int nfds;
};

struct keeper {
    struct kept *held;
    int count, room;
    /// The connected carTerm, or -1.
    int app;
    int ending;
};

static void let_go(struct kept *e) {
    for (int i = 0; i < e->nfds; i++) close(e->fds[i]);
    e->nfds = 0;
}

static void drop(struct keeper *k, const unsigned char *id) {
    for (int i = 0; i < k->count; i++) {
        if (memcmp(k->held[i].id, id, sizeof k->held[i].id) != 0) continue;
        let_go(&k->held[i]);
        k->held[i] = k->held[--k->count];
        return;
    }
}

static void answer(struct keeper *k, const struct carterm_keep_message *m, const int *fds, int nfds) {
    if (k->app >= 0 && carterm_keep_send(k->app, m, fds, nfds) != 0) { close(k->app); k->app = -1; }
}

/// One message of the connected carTerm.
static void hear(struct keeper *k) {
    struct carterm_keep_message m;
    int fds[CARTERM_KEEP_FDS], nfds;
    if (carterm_keep_receive(k->app, &m, fds, &nfds) <= 0) { close(k->app); k->app = -1; return; }
    if (m.what == 'K' && nfds > 0) {
        drop(k, m.id);
        if (k->count == k->room) {
            int room = k->room + 32;
            struct kept *more = realloc(k->held, sizeof *more * (size_t)room);
            if (more != NULL) { k->held = more; k->room = room; }
        }
        if (k->count < k->room) {
            struct kept *e = &k->held[k->count++];
            memcpy(e->id, m.id, sizeof e->id);
            memcpy(e->fds, fds, sizeof e->fds);
            e->nfds = nfds;
            return;
        }
    }
    for (int i = 0; i < nfds; i++) close(fds[i]);
    if (m.what == 'D') drop(k, m.id);
    if (m.what == 'Q') k->ending = 1;
    if (m.what == 'T') {
        struct carterm_keep_message a;
        memset(&a, 0, sizeof a);
        a.what = 'E';
        for (int i = 0; i < k->count; i++) {
            memcpy(a.id, k->held[i].id, sizeof a.id);
            answer(k, &a, k->held[i].fds, k->held[i].nfds);
        }
        memset(&a, 0, sizeof a);
        a.what = 'N';
        a.count = (uint32_t)k->count;
        answer(k, &a, NULL, 0);
    }
}

static int readable(int fd) {
    struct pollfd p = {fd, POLLIN, 0};
    return fd >= 0 && poll(&p, 1, 0) > 0;
}

void carterm_keeper_serve(int listener) {
    struct keeper k = {NULL, 0, 0, -1, 0};
    int met = 0;
    while (!k.ending && (k.app >= 0 || k.count > 0 || !met)) {
        struct pollfd p[2] = {{listener, POLLIN, 0}, {k.app, POLLIN, 0}};
        // carTerm connects right after it started us; if it does not, it is gone.
        int n = poll(p, k.app >= 0 ? 2 : 1, met ? -1 : 10000);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0 || (p[0].revents & (POLLNVAL | POLLERR | POLLHUP))) break;
        // All it still had to say, before a newcomer is told that it is there.
        while (!k.ending && readable(k.app)) hear(&k);
        if (k.ending || p[0].revents == 0) continue;
        int c = accept(listener, NULL, NULL);
        if (c < 0) continue;
        (void)fcntl(c, F_SETFD, FD_CLOEXEC);
        int on = 1;
        (void)setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
        struct timeval limit = {2, 0};
        (void)setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof limit);
        struct carterm_keep_message hello;
        memset(&hello, 0, sizeof hello);
        hello.count = 1;
        uid_t user = (uid_t)-1;
        gid_t group;
        if (getpeereid(c, &user, &group) != 0 || user != getuid() || k.app >= 0) {
            hello.what = 'B';
            (void)carterm_keep_send(c, &hello, NULL, 0);
            close(c);
            continue;
        }
        k.app = c;
        met = 1;
        hello.what = 'H';
        answer(&k, &hello, NULL, 0);
    }
    if (k.app >= 0) close(k.app);
    for (int i = 0; i < k.count; i++) let_go(&k.held[i]);
    free(k.held);
}

// MARK: Shared memory, sessions

int carterm_shared_memory(size_t size) {
    for (int i = 0; i < 16; i++) {
        char name[32];
        (void)snprintf(name, sizeof name, "/carterm.%08x%08x", arc4random(), arc4random());
        int fd = shm_open(name, O_RDWR | O_CREAT | O_EXCL, 0600);
        if (fd < 0) { if (errno == EEXIST) continue; return -1; }
        (void)shm_unlink(name);
        (void)fcntl(fd, F_SETFD, FD_CLOEXEC);
        if (ftruncate(fd, (off_t)size) != 0) return close_failed(fd);
        return fd;
    }
    return -1;
}

pid_t carterm_pty_session(int master_fd) {
    pid_t leader = tcgetsid(master_fd);
    return leader > 0 ? leader : -1;
}
