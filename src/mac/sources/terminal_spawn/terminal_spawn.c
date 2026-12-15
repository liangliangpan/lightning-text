#include "terminal_spawn.h"
#include <errno.h>
#include <signal.h>
#include <sys/stat.h>
#include <unistd.h>
#include <util.h>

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
