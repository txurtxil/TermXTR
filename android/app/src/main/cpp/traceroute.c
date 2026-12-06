#include <jni.h>
#include <sys/socket.h>
#include <sys/poll.h>
#include <time.h>
#include <linux/errqueue.h>
#include <netinet/in.h>
#include <unistd.h>
#include <string.h>
#include <stdio.h>

// v2.47.0 Atlas - traceroute rootless canonico: socket UDP con IP real
// del telefono (egreso por ruta normal + NAT) + IP_RECVERR: el kernel
// entrega cada ICMP time-exceeded con la IP del router (SO_EE_OFFENDER).
// Sin VpnService, sin TUN, sin consentimiento.

static long now_ms(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
}

static void ip2str(unsigned int ip_be, char* out) {
    unsigned char* b = (unsigned char*)&ip_be;
    sprintf(out, "%u.%u.%u.%u", b[0], b[1], b[2], b[3]);
}

JNIEXPORT jstring JNICALL
Java_com_example_linux_1container_TracerouteEngine_nativeTrace(
        JNIEnv* env, jclass clazz, jint targetIpN, jint sport, jint maxHops, jint timeoutMs) {
    (void)clazz; (void)sport;
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return (*env)->NewStringUTF(env, "[]");
    int one = 1;
    setsockopt(fd, IPPROTO_IP, IP_RECVERR, &one, sizeof(one));

    struct sockaddr_in dst; memset(&dst, 0, sizeof(dst));
    dst.sin_family = AF_INET;
    dst.sin_addr.s_addr = (unsigned int)targetIpN;

    char buf[8192]; int pos = 0;
    pos += snprintf(buf + pos, sizeof(buf) - pos, "[");
    int reached = 0;

    for (int ttl = 1; ttl <= maxHops && !reached; ttl++) {
        setsockopt(fd, IPPROTO_IP, IP_TTL, &ttl, sizeof(ttl));
        dst.sin_port = htons((unsigned short)(33434 + ttl));
        char payload = (char)(0x40 + ttl);
        long t0 = now_ms();
        sendto(fd, &payload, 1, 0, (struct sockaddr*)&dst, sizeof(dst));

        char hopIp[20] = ""; int have = 0;
        while (!have && !reached) {
            long rem = (long)timeoutMs - (now_ms() - t0);
            if (rem <= 0) break;
            struct pollfd pfd; pfd.fd = fd; pfd.events = POLLERR; pfd.revents = 0;
            int pr = poll(&pfd, 1, (int)rem);
            if (pr <= 0) break;
            char cbuf[512], db[64];
            struct msghdr msg; struct iovec iov;
            memset(&msg, 0, sizeof(msg));
            iov.iov_base = db; iov.iov_len = sizeof(db);
            msg.msg_iov = &iov; msg.msg_iovlen = 1;
            msg.msg_control = cbuf; msg.msg_controllen = sizeof(cbuf);
            ssize_t n = recvmsg(fd, &msg, MSG_ERRQUEUE);
            if (n < 0) break;
            for (struct cmsghdr* c = CMSG_FIRSTHDR(&msg); c != NULL; c = CMSG_NXTHDR(&msg, c)) {
                if (c->cmsg_level == IPPROTO_IP && c->cmsg_type == IP_RECVERR) {
                    struct sock_extended_err* e = (struct sock_extended_err*)CMSG_DATA(c);
                    if (e->ee_origin == SO_EE_ORIGIN_ICMP) {
                        struct sockaddr_in* off = (struct sockaddr_in*)SO_EE_OFFENDER(e);
                        if (e->ee_type == 11 && e->ee_code == 0) {
                            ip2str(off->sin_addr.s_addr, hopIp); have = 1;
                        } else if (e->ee_type == 3 && e->ee_code == 3) {
                            ip2str(dst.sin_addr.s_addr, hopIp); have = 1; reached = 1;
                        }
                    }
                }
            }
        }
        long ms = now_ms() - t0;
        if (pos > 1) pos += snprintf(buf + pos, sizeof(buf) - pos, ",");
        if (have) pos += snprintf(buf + pos, sizeof(buf) - pos,
            "{\"hop\":%d,\"ip\":\"%s\",\"ms\":%ld}", ttl, hopIp, ms);
        else pos += snprintf(buf + pos, sizeof(buf) - pos,
            "{\"hop\":%d,\"ip\":null,\"ms\":null}", ttl);
    }
    pos += snprintf(buf + pos, sizeof(buf) - pos, "]");
    close(fd);
    return (*env)->NewStringUTF(env, buf);
}
