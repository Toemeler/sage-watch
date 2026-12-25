// What a running process costs, from the outside: pmeter <seconds> <name=pid> ...
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

int main(int argc, char **argv) {
    int seconds = atoi(argv[1]), n = argc - 2;
    struct rusage_info_v6 *a = calloc(n, sizeof *a), *b = calloc(n, sizeof *b);
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    for (int i = 0; i < n; i++) proc_pid_rusage(atoi(strchr(argv[i + 2], '=') + 1), RUSAGE_INFO_V6, (rusage_info_t *)&a[i]);
    unsigned long long t0 = mach_absolute_time();
    sleep(seconds);
    for (int i = 0; i < n; i++) {
        if (proc_pid_rusage(atoi(strchr(argv[i + 2], '=') + 1), RUSAGE_INFO_V6, (rusage_info_t *)&b[i])) { printf("| %s | gone |\n", argv[i + 2]); continue; }
        double k = (double)tb.numer / tb.denom / 1e6, s = (mach_absolute_time() - t0) * k / 1000;
#define PER(f) ((b[i].f - a[i].f) / s)
        *strchr(argv[i + 2], '=') = 0;
        printf("| %s | %.1f | %.1f | %.1f | %.1f | %.1f | %.1f |\n", argv[i + 2], (PER(ri_user_time) + PER(ri_system_time)) * k,
               PER(ri_user_time) * k, PER(ri_system_time) * k, PER(ri_interrupt_wkups), PER(ri_pkg_idle_wkups), b[i].ri_phys_footprint / 1048576.0);
    }
    return 0;
}
