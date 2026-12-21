// procinfo.c —— 活动监视器同源的进程实时指标（libproc / proc_pid_rusage）
// 输出 TSV：pid, name, cpu_ns, phys_footprint, disk_read, disk_write, energy_nj, billed_energy, instructions
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <mach/mach_time.h>
#include <libproc.h>
#include <sys/resource.h>

int main(void) {
    int n = proc_listallpids(NULL, 0);
    if (n <= 0) return 1;
    pid_t *pids = calloc((size_t)n + 32, sizeof(pid_t));
    if (!pids) return 1;
    int got = proc_listallpids(pids, (int)((n + 32) * sizeof(pid_t)));

    mach_timebase_info_data_t tb = { 1, 1 };
    mach_timebase_info(&tb);

    for (int i = 0; i < got; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct rusage_info_v6 ri;
        memset(&ri, 0, sizeof(ri));
        if (proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, (rusage_info_t *)&ri) != 0) continue;
        char name[256] = {0};
        if (proc_name(pid, name, sizeof(name)) <= 0) continue;
        for (char *p = name; *p; p++) {
            if (*p == '\t' || *p == '\n' || *p == '\r') *p = ' ';
        }
        unsigned long long ticks = ri.ri_user_time + ri.ri_system_time;
        unsigned long long cpuNs = (unsigned long long)((__uint128_t)ticks * tb.numer / tb.denom);
        printf("%d\t%s\t%llu\t%llu\t%llu\t%llu\t%llu\t%llu\t%llu\n",
            pid, name, cpuNs,
            (unsigned long long)ri.ri_phys_footprint,
            (unsigned long long)ri.ri_diskio_bytesread,
            (unsigned long long)ri.ri_diskio_byteswritten,
            (unsigned long long)ri.ri_energy_nj,
            (unsigned long long)ri.ri_billed_energy,
            (unsigned long long)ri.ri_instructions);
    }
    free(pids);
    return 0;
}
