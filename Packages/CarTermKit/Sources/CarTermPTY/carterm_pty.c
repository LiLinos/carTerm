// carTerm: pseudo-terminal spawning (technical-design.md §4.7). GPL-3.0-or-later.
#include "carterm_pty.h"

#include <errno.h>
#include <signal.h>
#include <string.h>
#include <sys/ioctl.h>
#include <termios.h>
#include <unistd.h>
#ifdef __APPLE__
#include <util.h>
#else
#include <pty.h>
#endif

int carterm_pty_spawn(const char *path, char *const argv[], char *const envp[], const char *cwd,
                      unsigned short cols, unsigned short rows, unsigned short px_w, unsigned short px_h,
                      int *master_fd, pid_t *pid) {
    struct winsize ws;
    memset(&ws, 0, sizeof ws);
    ws.ws_col = cols;
    ws.ws_row = rows;
    ws.ws_xpixel = px_w;
    ws.ws_ypixel = px_h;

    int master = -1;
    // forkpty: openpty + fork + login_tty (setsid, TIOCSCTTY, dup2 onto 0/1/2).
    pid_t child = forkpty(&master, NULL, NULL, &ws);
    if (child < 0) return -1;
    if (child == 0) {
        // Child: async-signal-safe calls only.
        if (cwd != NULL) (void)chdir(cwd);
        // Default dispositions and an empty mask, whatever the app had set (SIGPIPE, ...).
        struct sigaction sa;
        memset(&sa, 0, sizeof sa);
        sa.sa_handler = SIG_DFL;
        for (int s = 1; s < NSIG; s++) (void)sigaction(s, &sa, NULL);
        sigset_t none;
        sigemptyset(&none);
        (void)sigprocmask(SIG_SETMASK, &none, NULL);
        execve(path, argv, envp);
        _exit(127);
    }
    *master_fd = master;
    *pid = child;
    return 0;
}

int carterm_pty_resize(int master_fd, unsigned short cols, unsigned short rows,
                       unsigned short px_w, unsigned short px_h) {
    struct winsize ws;
    memset(&ws, 0, sizeof ws);
    ws.ws_col = cols;
    ws.ws_row = rows;
    ws.ws_xpixel = px_w;
    ws.ws_ypixel = px_h;
    return ioctl(master_fd, TIOCSWINSZ, &ws);
}

pid_t carterm_pty_foreground(int master_fd) {
    pid_t pgrp = -1;
    if (ioctl(master_fd, TIOCGPGRP, &pgrp) != 0) return -1;
    return pgrp;
}
