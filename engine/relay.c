/* Joins the VM with Windows without using the network, over Hyper-V sockets (vsock):
 *
 *  - Windows to dockerd: whatever reaches vsock port ENGINE_PORT goes to /var/run/docker.sock.
 *  - A container to Windows: an iptables rule brings here whatever is sent to HOST_IP, on any port; a
 *    connection to Runbay is opened, it is told the port, and it joins it to its own localhost.
 *
 * Each connection has two threads, one per direction, so a slow side does not block the other. When one
 * direction ends the other goes on. A connection that cannot be made is reset, so that the container
 * sees it refused instead of empty.
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#include <linux/vm_sockets.h>

#define ENGINE_PORT 2375
#define HOST_PORT 2376
#define REDIRECT_PORT 61375
#define HOST_IP "192.168.127.254"
#define SO_ORIGINAL_DST 80
#define BUFFER_SIZE 65536

struct connection { int a, b, users; pthread_mutex_t lock; };
struct direction { struct connection *p; int from, to; };

static void release_connection(struct connection *p) {
    pthread_mutex_lock(&p->lock);
    int left = --p->users;
    pthread_mutex_unlock(&p->lock);
    if (left) return;
    close(p->a); close(p->b);
    pthread_mutex_destroy(&p->lock);
    free(p);
}

static void *copy_direction(void *arg) {
    struct direction l = *(struct direction *)arg;
    free(arg);
    char *buf = malloc(BUFFER_SIZE);
    while (buf) {
        ssize_t n = read(l.from, buf, BUFFER_SIZE);
        if (n < 0 && errno == EINTR) continue;
        if (n == 0) { shutdown(l.to, SHUT_WR); break; }
        ssize_t at = 0;
        while (n > 0 && at < n) {
            ssize_t w = write(l.to, buf + at, n - at);
            if (w < 0 && errno == EINTR) continue;
            if (w <= 0) { n = -1; break; }
            at += w;
        }
        if (n < 0) { shutdown(l.from, SHUT_RDWR); shutdown(l.to, SHUT_RDWR); break; }
    }
    free(buf);
    release_connection(l.p);
    return 0;
}

static int start_thread(void *(*f)(void *), void *arg) {
    pthread_t t; pthread_attr_t at;
    pthread_attr_init(&at);
    pthread_attr_setstacksize(&at, 65536);
    pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
    int bad = pthread_create(&t, &at, f, arg);
    pthread_attr_destroy(&at);
    return !bad;
}

static void join_sockets(int a, int b) {
    struct connection *p = malloc(sizeof *p);
    struct direction *x = malloc(sizeof *x), *y = malloc(sizeof *y);
    if (!p || !x || !y) { free(p); free(x); free(y); close(a); close(b); return; }
    p->a = a; p->b = b; p->users = 2; pthread_mutex_init(&p->lock, 0);
    *x = (struct direction){p, a, b}; *y = (struct direction){p, b, a};
    if (!start_thread(copy_direction, x)) { free(x); shutdown(a, SHUT_RDWR); shutdown(b, SHUT_RDWR); release_connection(p); }
    if (!start_thread(copy_direction, y)) { free(y); shutdown(a, SHUT_RDWR); shutdown(b, SHUT_RDWR); release_connection(p); }
}

static void *to_engine(void *arg) {
    int c = (int)(intptr_t)arg, s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    struct sockaddr_un u = { .sun_family = AF_UNIX, .sun_path = "/var/run/docker.sock" };
    if (s < 0 || connect(s, (void *)&u, sizeof u)) { if (s >= 0) close(s); close(c); return 0; }
    join_sockets(c, s);
    return 0;
}

static void *to_windows(void *arg) {
    int c = (int)(intptr_t)arg, s = -1, one = 1;
    struct sockaddr_in to; socklen_t len = sizeof to;
    struct sockaddr_vm v = { .svm_family = AF_VSOCK, .svm_cid = VMADDR_CID_HOST, .svm_port = HOST_PORT };
    struct linger now = { 1, 0 };
    char ok = 0;
    if (getsockopt(c, SOL_IP, SO_ORIGINAL_DST, &to, &len) || to.sin_addr.s_addr != inet_addr(HOST_IP)) goto refuse;
    s = socket(AF_VSOCK, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (s < 0 || connect(s, (void *)&v, sizeof v)) goto refuse;
    if (write(s, &to.sin_port, 2) != 2 || read(s, &ok, 1) != 1 || ok != 1) goto refuse;
    setsockopt(c, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    join_sockets(c, s);
    return 0;
refuse:
    setsockopt(c, SOL_SOCKET, SO_LINGER, &now, sizeof now);
    if (s >= 0) close(s);
    close(c);
    return 0;
}

static void *serve(int l, void *(*f)(void *)) {
    for (;;) {
        int c = accept4(l, 0, 0, SOCK_CLOEXEC);
        if (c < 0) { if (errno == EMFILE || errno == ENFILE || errno == ENOMEM) usleep(100000); continue; }
        if (!start_thread(f, (void *)(intptr_t)c)) close(c);
    }
    return 0;
}

static void *serve_containers(void *arg) {
    int one = 1, l = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(REDIRECT_PORT) };
    (void)arg;
    setsockopt(l, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    if (bind(l, (void *)&a, sizeof a) || listen(l, 128)) { perror("relay: containers"); return 0; }
    return serve(l, to_windows);
}

int main(void) {
    signal(SIGPIPE, SIG_IGN);
    int l = socket(AF_VSOCK, SOCK_STREAM | SOCK_CLOEXEC, 0);
    struct sockaddr_vm v = { .svm_family = AF_VSOCK, .svm_cid = VMADDR_CID_ANY, .svm_port = ENGINE_PORT };
    if (l < 0 || bind(l, (void *)&v, sizeof v) || listen(l, 128)) { perror("relay: engine"); return 1; }
    start_thread(serve_containers, 0);
    serve(l, to_engine);
    return 0;
}
