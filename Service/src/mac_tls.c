// TLS as the system has it, for `at.rs`: no library for that comes along. GPL-3.0-or-later.
#include <Network/Network.h>
#include <pthread.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <unistd.h>

struct way { nw_connection_t to; int here; };

static bool all(int fd, const uint8_t *b, size_t n) {
    while (n > 0) {
        ssize_t w = write(fd, b, n);
        if (w <= 0) return false;
        b += w, n -= (size_t)w;
    }
    return true;
}
static void take(nw_connection_t c, int fd) {
    nw_connection_receive(c, 1, 256 << 10, ^(dispatch_data_t d, nw_content_context_t x, bool last, nw_error_t e) {
        (void)x;
        bool ok = d == NULL || dispatch_data_apply(d, ^bool(dispatch_data_t r, size_t at, const void *b, size_t n) {
            (void)r, (void)at;
            return all(fd, b, n);
        });
        if (!ok || e != NULL || last) shutdown(fd, SHUT_RDWR);
        else take(c, fd);
    });
}
static void *give(void *p) {
    struct way *w = p;
    uint8_t b[32 << 10];
    ssize_t n;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    while ((n = read(w->here, b, sizeof b)) > 0) {
        dispatch_data_t d = dispatch_data_create(b, (size_t)n, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        __block bool ok = true;
        nw_connection_send(w->to, d, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, false, ^(nw_error_t e) {
            ok = e == NULL;
            dispatch_semaphore_signal(done);
        });
        dispatch_release(d);
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        if (!ok) break;
    }
    nw_connection_cancel(w->to);
    return NULL;
}

// A socket whose other end is that program, over TLS to its name. -1: it is not there, or not who it should be.
// `at`: the address, when the system does not know the name.
int carterm_secure(const char *host, const char *port, const char *at, int seconds) {
    int ends[2], on = 1;
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends) != 0) return -1;
    setsockopt(ends[1], SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    nw_parameters_t p = nw_parameters_create_secure_tcp(^(nw_protocol_options_t o) {
        sec_protocol_options_t t = nw_tls_copy_sec_protocol_options(o);
        sec_protocol_options_add_tls_application_protocol(t, "http/1.1");
        sec_protocol_options_set_tls_server_name(t, host);
        sec_release(t);
    }, ^(nw_protocol_options_t o) {
        nw_tcp_options_set_no_delay(o, true);
        nw_tcp_options_set_enable_keepalive(o, true);
        nw_tcp_options_set_keepalive_idle_time(o, 15);
        nw_tcp_options_set_keepalive_interval(o, 5);
        nw_tcp_options_set_keepalive_count(o, 3);
    });
    nw_endpoint_t e = nw_endpoint_create_host(at, port);
    nw_connection_t c = nw_connection_create(e, p);
    nw_release(e), nw_release(p);
    dispatch_semaphore_t known = dispatch_semaphore_create(0);
    __block bool ready = false;
    int here = ends[1];
    nw_connection_set_queue(c, dispatch_queue_create("carterm.way", NULL));
    nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t s, nw_error_t err) {
        // Waiting: for a network, or it was refused; ssh would not wait either.
        if (s == nw_connection_state_ready) ready = true;
        else if (s == nw_connection_state_failed || s == nw_connection_state_cancelled || (s == nw_connection_state_waiting && err != NULL && !ready)) shutdown(here, SHUT_RDWR);
        else return;
        dispatch_semaphore_signal(known);
    });
    nw_connection_start(c);
    dispatch_semaphore_wait(known, dispatch_time(DISPATCH_TIME_NOW, (int64_t)seconds * NSEC_PER_SEC));
    struct way *w = malloc(sizeof *w);
    pthread_t t;
    if (!ready || w == NULL) {
        nw_connection_cancel(c);
        close(ends[0]);
        free(w);
        return -1;
    }
    w->to = c, w->here = here;
    take(c, here);
    pthread_create(&t, NULL, give, w);
    pthread_detach(t);
    return ends[0];
}
