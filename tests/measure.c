#include <libproc.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>
#include <stdio.h>
#include <stdlib.h>

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    int pid = atoi(argv[1]), seconds = atoi(argv[2]);
    if (pid <= 1 || seconds < 1 || seconds > 300) return 2;
    struct rusage_info_v4 first = {0}, last = {0};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&first) != 0) { perror("rusage start"); return 1; }
    double start = now();
    sleep(seconds);
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&last) != 0) { perror("rusage end"); return 1; }
    double elapsed = now() - start;
    unsigned long long cpu = last.ri_user_time + last.ri_system_time - first.ri_user_time - first.ri_system_time;
    printf("{\"pid\":%d,\"seconds\":%.3f,\"cpu_ms\":%.3f,\"cpu_percent_one_core\":%.6f,\"disk_read_bytes\":%llu,\"disk_write_bytes\":%llu,\"interrupt_wakeups\":%llu,\"idle_wakeups\":%llu,\"physical_footprint_bytes\":%llu}\n", pid, elapsed, cpu / 1e6, cpu / 1e9 / elapsed * 100,
        last.ri_diskio_bytesread - first.ri_diskio_bytesread,
        last.ri_diskio_byteswritten - first.ri_diskio_byteswritten,
        last.ri_interrupt_wkups - first.ri_interrupt_wkups,
        last.ri_pkg_idle_wkups - first.ri_pkg_idle_wkups,
        last.ri_phys_footprint);
    return 0;
}
