// What the service asks macOS for. GPL-3.0-or-later.
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/ps/IOPSKeys.h>
#include <IOKit/pwr_mgt/IOPMLib.h>
#include <os/log.h>

// To carTerm's own log (`make logs`).
void carterm_log(const char *s, int bad) {
    static os_log_t log;
    if (log == NULL) log = os_log_create("dev.carterm.CarTerm", "Service");
    os_log_with_type(log, bad ? OS_LOG_TYPE_ERROR : OS_LOG_TYPE_INFO, "%{public}s", s);
}

int carterm_plugged_in(void) {
    CFTypeRef now = IOPSCopyPowerSourcesInfo();
    if (now == NULL) return 0;
    CFStringRef from = IOPSGetProvidingPowerSourceType(now);
    int is = from != NULL && CFEqual(from, CFSTR(kIOPSACPowerValue));
    CFRelease(now);
    return is;
}

// Only the system: the screen goes dark as ever.
void carterm_stay_awake(int on) {
    static IOPMAssertionID a = kIOPMNullAssertionID;
    if (on && a == kIOPMNullAssertionID) {
        if (IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionLevelOn, CFSTR("carTerm is reached from another device"), &a) != kIOReturnSuccess) a = kIOPMNullAssertionID;
    } else if (!on && a != kIOPMNullAssertionID) {
        IOPMAssertionRelease(a);
        a = kIOPMNullAssertionID;
    }
}
