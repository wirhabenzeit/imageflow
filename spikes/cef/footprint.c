// Physical footprint, including compressed memory. Invoke once per process-tree sample.
#include <errno.h>
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        struct rusage_info_v4 info;
        int pid = atoi(argv[i]);
        if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&info)) {
            if (errno == ESRCH) return 2;
            perror(argv[i]);
            return 1;
        }
        printf("%d %llu\n", pid, (unsigned long long)info.ri_phys_footprint);
    }
}
