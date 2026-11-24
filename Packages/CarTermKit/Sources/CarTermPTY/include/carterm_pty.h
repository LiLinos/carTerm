// carTerm: pseudo-terminal spawning for host-managed terminal IO (technical-design.md §4.7).
// Part of carTerm, Apache License 2.0.
#ifndef CARTERM_PTY_H
#define CARTERM_PTY_H

#include <sys/types.h>

/// Starts `path` with `argv` / `envp` on a new pseudo-terminal of `cols` x `rows` (pixel
/// size `px_w` x `px_h`), in its own session with the terminal as controlling terminal,
/// working directory `cwd` (ignored if it cannot be entered). Returns 0 and sets
/// `*master_fd` and `*pid`, or -1 with errno set. The child does nothing between fork and
/// exec but chdir, reset signal dispositions and execve, so it is safe in a multithreaded
/// process.
int carterm_pty_spawn(const char *path, char *const argv[], char *const envp[], const char *cwd,
                      unsigned short cols, unsigned short rows, unsigned short px_w, unsigned short px_h,
                      int *master_fd, pid_t *pid);

/// TIOCSWINSZ on the master side. Returns 0 or -1.
int carterm_pty_resize(int master_fd, unsigned short cols, unsigned short rows,
                       unsigned short px_w, unsigned short px_h);

/// The terminal's foreground process group (TIOCGPGRP on the master), or -1.
pid_t carterm_pty_foreground(int master_fd);

#endif
