// S9, first experiment: whom does macOS hold responsible for a program that a background
// service started on a terminal? One binary, three roles: the app, its service, and the
// program that looks. Nothing here ever makes the system ask the user (preflight only).
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <libproc.h>
#include <pwd.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include <util.h>
#include <mach-o/dyld.h>

static char me[4096], dir[4096];
static void say(const char *s) {
    char p[4200]; snprintf(p, sizeof p, "%s/out", dir);
    FILE *f = fopen(p, "a"); fputs(s, f); fclose(f);
}

static void look(const char *tag) {
    pid_t (*responsible)(pid_t) = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
    void *tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_LAZY);
    int (*preflight)(CFStringRef, CFDictionaryRef) = tcc ? dlsym(tcc, "TCCAccessPreflight") : NULL;
    pid_t r = responsible ? responsible(getpid()) : -1;
    char path[PROC_PIDPATHINFO_MAXSIZE] = "(gone)", line[8192];
    proc_pidpath(r, path, sizeof path);
    int a = preflight ? preflight(CFSTR("kTCCServiceSystemPolicyDocumentsFolder"), NULL) : -1;
    snprintf(line, sizeof line, "%-34s pid %d parent %d responsible %d %s documents=%d\n", tag, getpid(), getppid(), r, path, a);
    say(line);
}

// As carTerm starts what runs in a tab: login, bash, the program (technical-design.md §4.7).
static void run(const char *tag) {
    int m; char cmd[9000]; const char *user = getpwuid(getuid())->pw_name;
    snprintf(cmd, sizeof cmd, "exec '%s' look '%s' '%s'", me, dir, tag);
    pid_t p = forkpty(&m, NULL, NULL, NULL);
    if (p == 0) { execl("/usr/bin/login", "login", "-q", "-flp", user, "/bin/bash", "--noprofile", "--norc", "-c", cmd, NULL); _exit(127); }
    char b[4096]; while (read(m, b, sizeof b) > 0) {}
    waitpid(p, NULL, 0); close(m);
}

int main(int argc, char **argv) {
    uint32_t n = sizeof me; _NSGetExecutablePath(me, &n);
    if (argc > 3 && !strcmp(argv[1], "look")) { strcpy(dir, argv[2]); look(argv[3]); return 0; }
    if (argc > 2 && !strcmp(argv[1], "service")) {
        // Does what the file `do` says: `run <tag>`, `exec`, `end`.
        strcpy(dir, argv[2]); char p[4200], q[4200], l[512]; snprintf(p, sizeof p, "%s/do", dir); snprintf(q, sizeof q, "%s/did", dir);
        snprintf(l, sizeof l, "service pid %d\n", getpid()); say(l);
        for (;; usleep(50000)) {
            FILE *f = fopen(p, "r"); if (!f) continue;
            l[0] = 0; fgets(l, sizeof l, f); fclose(f); l[strcspn(l, "\n")] = 0; rename(p, q);
            if (!strncmp(l, "run ", 4)) run(l + 4);
            else if (!strcmp(l, "exec")) execv(me, argv);
            else if (!strcmp(l, "end")) return 0;
        }
    }
    // The app. Its folder for notes comes with the launch.
    strcpy(dir, argv[1]); char l[256]; snprintf(l, sizeof l, "app pid %d\n", getpid()); say(l);
    run("started by the app itself");
    char helper[4300]; strcpy(helper, me); strcpy(strstr(helper, "/MacOS/"), "/Helpers/service");
    if (argc > 2) {     // with a service
        posix_spawnattr_t a; posix_spawnattr_init(&a); posix_spawnattr_setflags(&a, POSIX_SPAWN_SETSID);
        char *args[] = {helper, "service", dir, NULL}; extern char **environ; pid_t s;
        posix_spawn(&s, helper, NULL, &a, args, environ);
    }
    for (;;) sleep(100);
}
