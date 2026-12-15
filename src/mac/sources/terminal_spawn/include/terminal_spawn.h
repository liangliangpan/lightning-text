#pragma once
#include <sys/types.h>
#include <sys/ioctl.h>

pid_t lt_spawn_terminal(int *master, dev_t *tty, struct winsize *size, const char *cwd,
                        char *const argv[], char *const envp[]);
