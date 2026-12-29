// The service writes to carTerm's own log (`make logs`). GPL-3.0-or-later.
#include <os/log.h>

void carterm_log(const char *s, int bad) {
    static os_log_t log;
    if (log == NULL) log = os_log_create("dev.carterm.CarTerm", "Service");
    os_log_with_type(log, bad ? OS_LOG_TYPE_ERROR : OS_LOG_TYPE_INFO, "%{public}s", s);
}
