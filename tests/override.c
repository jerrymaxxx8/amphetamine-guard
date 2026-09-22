// One controlled write of 0, only with an open lid and an already enabled gate.
// The installed guard must independently detect and repair it.
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <sys/wait.h>
#include <unistd.h>
#include <stdio.h>
#include <time.h>

static io_service_t root;
static int get(CFStringRef key) {
    CFTypeRef value = IORegistryEntryCreateCFProperty(root, key, 0, 0);
    if (!value) return -1;
    int result = -1;
    if (CFGetTypeID(value) == CFBooleanGetTypeID()) result = CFBooleanGetValue(value);
    else if (CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue(value, kCFNumberIntType, &result);
    CFRelease(value);
    return result;
}
static double now(void) {
    struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}
int main(void) {
    root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if (!root || get(CFSTR("AppleClamshellState")) != 0 || get(CFSTR("SleepDisabled")) != 1) {
        fprintf(stderr, "Refused: requires lid open and active gate\n"); return 2;
    }
    double began = now();
    pid_t child = fork();
    if (child == 0) { execl("/usr/bin/sudo", "sudo", "-n", "/usr/bin/pmset", "-a", "disablesleep", "0", NULL); _exit(127); }
    if (child < 0) return 2;
    int status; waitpid(child, &status, 0);
    if (!WIFEXITED(status) || WEXITSTATUS(status)) return 2;
    double completed = now();
    int observedZero = 0;
    do {
        int state = get(CFSTR("SleepDisabled"));
        if (state == 0) observedZero = 1;
        if (state == 1) {
            printf("{\"restored\":true,\"observed_zero\":%s,\"ms_from_command_start\":%.3f,\"ms_after_command\":%.3f}\n", observedZero ? "true" : "false", (now()-began)*1000, (now()-completed)*1000);
            return 0;
        }
        usleep(10000);
    } while (now()-completed < 13);
    fprintf(stderr, "FAILED: not restored after 13s\n"); return 1;
}
