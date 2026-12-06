/* oscsend: minimal OSC-over-UDP sender for scsynth (the Brick has no sclang/python).
 *
 *   oscsend [-w ms] <port> <address> [types [args...]]
 *     types: i = int32, f = float32, s = string
 *     -w ms: wait for one reply and print it (e.g. /status -> /status.reply)
 *
 *   oscsend 57110 /s_new siiisf bc_sine 1000 0 0 freq 220
 *   oscsend -w 500 57110 /status
 */
#include <arpa/inet.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static size_t put_str(char *b, size_t n, const char *s) {
    size_t l = strlen(s) + 1, p = (l + 3) & ~3u;
    memset(b + n, 0, p); memcpy(b + n, s, l - 1); return n + p;
}
static size_t put_u32(char *b, size_t n, uint32_t v) { v = htonl(v); memcpy(b + n, &v, 4); return n + 4; }

static void print_reply(const char *b, ssize_t len) {
    const char *addr = b; size_t n = (strlen(addr) + 4) & ~3u;
    if (n >= (size_t)len || b[n] != ',') { printf("%s\n", addr); return; }
    const char *tt = b + n + 1; n = (n + strlen(b + n) + 4) & ~3u;
    printf("%s", addr);
    for (; *tt && n + 4 <= (size_t)len; tt++) {
        uint32_t v; memcpy(&v, b + n, 4); v = ntohl(v);
        if (*tt == 'i') { printf(" %d", (int32_t)v); n += 4; }
        else if (*tt == 'f') { float f; memcpy(&f, &v, 4); printf(" %g", f); n += 4; }
        else if (*tt == 'd' && n + 8 <= (size_t)len) {
            uint64_t u = ((uint64_t)v << 32); uint32_t lo; memcpy(&lo, b + n + 4, 4);
            u |= ntohl(lo); double d; memcpy(&d, &u, 8); printf(" %g", d); n += 8; }
        else if (*tt == 's') { printf(" %s", b + n); n = (n + strlen(b + n) + 4) & ~3u; }
        else break;
    }
    printf("\n");
}

int main(int argc, char **argv) {
    int wait_ms = -1, a = 1;
    if (a + 1 < argc && !strcmp(argv[a], "-w")) { wait_ms = atoi(argv[a + 1]); a += 2; }
    if (argc - a < 2) { fprintf(stderr, "usage: oscsend [-w ms] port /addr [types args...]\n"); return 2; }
    int port = atoi(argv[a]); const char *addr = argv[a + 1];
    const char *types = argc - a > 2 ? argv[a + 2] : "";
    int nargs = argc - a - 3 < 0 ? 0 : argc - a - 3;
    if ((int)strlen(types) != nargs) { fprintf(stderr, "type/arg count mismatch\n"); return 2; }

    char buf[2048], tt[64] = ","; size_t n = 0;
    strncat(tt, types, sizeof tt - 2);
    n = put_str(buf, n, addr); n = put_str(buf, n, tt);
    for (int i = 0; types[i]; i++) {
        const char *v = argv[a + 3 + i];
        if (n > sizeof buf - 300) { fprintf(stderr, "message too long\n"); return 2; }
        if (types[i] == 'i') n = put_u32(buf, n, (uint32_t)strtol(v, 0, 10));
        else if (types[i] == 'f') { float f = strtof(v, 0); uint32_t u; memcpy(&u, &f, 4); n = put_u32(buf, n, u); }
        else if (types[i] == 's') n = put_str(buf, n, v);
        else { fprintf(stderr, "bad type %c\n", types[i]); return 2; }
    }
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    struct sockaddr_in to = { .sin_family = AF_INET, .sin_port = htons(port) };
    inet_pton(AF_INET, "127.0.0.1", &to.sin_addr);
    if (sendto(s, buf, n, 0, (struct sockaddr *)&to, sizeof to) < 0) { perror("sendto"); return 1; }
    if (wait_ms >= 0) {
        struct pollfd p = { .fd = s, .events = POLLIN };
        if (poll(&p, 1, wait_ms) <= 0) { fprintf(stderr, "no reply\n"); return 1; }
        ssize_t r = recv(s, buf, sizeof buf - 1, 0);
        if (r > 0) { buf[r] = 0; print_reply(buf, r); }
    }
    close(s); return 0;
}
