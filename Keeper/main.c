// carterm-keeper: holds carTerm's terminals while carTerm is away (technical-design.md §20.2).
// carTerm starts it with a listening Unix socket as descriptor 3. GPL-3.0-or-later.
#include "carterm_keeper.h"

#include <sys/resource.h>
#include <unistd.h>

int main(void) {
    // Not to keep a volume from being ejected.
    (void)chdir("/");
    // Two descriptors for each terminal; the usual limit is 256.
    struct rlimit most = {4096, 4096};
    (void)setrlimit(RLIMIT_NOFILE, &most);
    carterm_keeper_serve(3);
    return 0;
}
