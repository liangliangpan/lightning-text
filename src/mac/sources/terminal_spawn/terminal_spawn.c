#include "terminal_spawn.h"
#include <errno.h>
#include <signal.h>
#include <sys/stat.h>
#include <unistd.h>
#include <util.h>
#include <libproc.h>

// Opening a slave with posix_spawn on macOS does not make it a controlling
// terminal. Explicitly acquire it so zsh can manage foreground process groups.
// Never enter Swift, allocate or call Objective-C in the child before exec.
pid_t lt_spawn_terminal(int *master, dev_t *tty, struct winsize *size, const char *cwd,
                        char *const argv[], char *const envp[]) {
    int slave;
    if (openpty(master, &slave, NULL, NULL, size) == -1) return -1;
    struct stat st;
    if (fstat(slave, &st) == 0) *tty = st.st_rdev;
    int limit = getdtablesize();
    pid_t child = fork();
    if (child == 0) {
        if (setsid() < 0 || ioctl(slave, TIOCSCTTY, 0) < 0) _exit(126);
        for (int i = 0; i < 3; i++) {
            if (dup2(slave, i) < 0) _exit(126);
        }
        for (int i = 3; i < limit; i++) close(i);
        sigset_t mask;
        sigemptyset(&mask);
        sigprocmask(SIG_SETMASK, &mask, NULL);
        signal(SIGPIPE, SIG_DFL);
        if (chdir(cwd) == 0) execve(argv[0], argv, envp);
        const char message[] = "Could not open the working directory or start the shell.\r\n";
        write(STDERR_FILENO, message, sizeof(message)-1);
        _exit(127);
    }
    int error = errno;
    close(slave);
    if (child < 0) {
        close(*master);
        *master = -1;
        errno = error;
    }
    return child;
}

// Older macOS SDKs do not expose libproc's functions through the Swift Darwin
// module. These thin wrappers keep the callers portable across SDK versions.
int lt_proc_pidpath(pid_t pid, void *buffer, uint32_t size) {
    return proc_pidpath(pid, buffer, size);
}
int lt_proc_pidinfo(pid_t pid, int flavor, uint64_t arg, void *buffer, int size) {
    return proc_pidinfo(pid, flavor, arg, buffer, size);
}
int lt_proc_listchildpids(pid_t ppid, void *buffer, int size) {
    return proc_listchildpids(ppid, buffer, size);
}
int lt_proc_listpids(uint32_t type, uint32_t typeinfo, void *buffer, int size) {
    return proc_listpids(type, typeinfo, buffer, size);
}
