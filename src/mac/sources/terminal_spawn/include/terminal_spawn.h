#pragma once
#include <sys/types.h>
#include <sys/ioctl.h>
#include <stdint.h>

pid_t lt_spawn_terminal(int *master, dev_t *tty, struct winsize *size, const char *cwd,
                        char *const argv[], char *const envp[]);

int lt_proc_pidpath(pid_t pid, void *buffer, uint32_t size);
int lt_proc_pidinfo(pid_t pid, int flavor, uint64_t arg, void *buffer, int size);
int lt_proc_listchildpids(pid_t ppid, void *buffer, int size);
int lt_proc_listpids(uint32_t type, uint32_t typeinfo, void *buffer, int size);
