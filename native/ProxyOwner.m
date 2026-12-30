// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <arpa/inet.h>
#import <libproc.h>
#import <stdlib.h>
#import <sys/socket.h>
#import <unistd.h>
#import "ProxyLease.h"

// Accessed only from the daemon's serialized lifecycle queue. Neither a PID
// nor a loopback port by itself identifies an approved proxy listener.
typedef struct {
    pid_t pid, parent;
    uid_t uid;
    uint64_t seconds, micros;
    int port, fd;
    uint64_t generation;
} Listener;
static Listener current;

static BOOL childInfo(const Listener *owner, struct proc_bsdinfo *info) {
    return proc_pidinfo(owner->pid, PROC_PIDTBSDINFO, 0, info, sizeof(*info)) == sizeof(*info) &&
        info->pbi_pid == (uint32_t)owner->pid && info->pbi_ppid == (uint32_t)owner->parent &&
        info->pbi_uid == owner->uid && info->pbi_ruid == owner->uid && info->pbi_svuid == owner->uid;
}

static BOOL bundledChild(const Listener *owner) {
    char app[PROC_PIDPATHINFO_MAXSIZE] = {0}, core[PROC_PIDPATHINFO_MAXSIZE] = {0};
    if (proc_pidpath(owner->parent, app, sizeof(app)) <= 0 ||
        proc_pidpath(owner->pid, core, sizeof(core)) <= 0) return NO;
    NSString *client = [NSString stringWithUTF8String:app];
    if (![client hasSuffix:@"/Contents/MacOS/IRSPEEDY"]) return NO;
    NSString *contents = client.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    return [[contents stringByAppendingPathComponent:@"Helpers/ThroneCore"]
            isEqualToString:[NSString stringWithUTF8String:core]];
}

static BOOL signedCore(pid_t pid) {
    SecCodeRef own = NULL, guest = NULL;
    SecStaticCodeRef binary = NULL;
    SecRequirementRef requirement = NULL;
    CFDictionaryRef info = NULL;
    @try {
        if (SecCodeCopySelf(kSecCSDefaultFlags, &own) != errSecSuccess ||
            SecCodeCopyStaticCode(own, kSecCSDefaultFlags, &binary) != errSecSuccess ||
            SecCodeCopySigningInformation(binary, kSecCSSigningInformation, &info) != errSecSuccess)
            return NO;
        NSString *team = ((__bridge NSDictionary *)info)[(__bridge NSString *)kSecCodeInfoTeamIdentifier];
        if (![team isKindOfClass:NSString.class] || team.length != 10 ||
            [team rangeOfString:@"^[A-Z0-9]{10}$" options:NSRegularExpressionSearch].location == NSNotFound)
            return NO;
        NSString *rule = [NSString stringWithFormat:
            @"anchor apple generic and identifier \"com.irspeedy.client.mac.core\" and "
            @"certificate leaf[subject.OU] = \"%@\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists", team];
        NSDictionary *attributes = @{(__bridge NSString *)kSecGuestAttributePid: @(pid)};
        return SecRequirementCreateWithString((__bridge CFStringRef)rule, kSecCSDefaultFlags, &requirement) == errSecSuccess &&
            SecCodeCopyGuestWithAttributes(NULL, (__bridge CFDictionaryRef)attributes, kSecCSDefaultFlags, &guest) == errSecSuccess &&
            SecCodeCheckValidity(guest, kSecCSDefaultFlags, requirement) == errSecSuccess;
    } @finally {
        if (guest) CFRelease(guest);
        if (requirement) CFRelease(requirement);
        if (info) CFRelease(info);
        if (binary) CFRelease(binary);
        if (own) CFRelease(own);
    }
}

static BOOL socketMatches(pid_t pid, int fd, int port, uint64_t *generation) {
    struct socket_fdinfo item;
    if (proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, &item, sizeof(item)) != sizeof(item)) return NO;
    const struct socket_info *socket = &item.psi;
    const struct tcp_sockinfo *tcp = &socket->soi_proto.pri_tcp;
    const struct in_sockinfo *ip = &tcp->tcpsi_ini;
    if (socket->soi_kind != SOCKINFO_TCP || socket->soi_family != AF_INET ||
        socket->soi_type != SOCK_STREAM || socket->soi_protocol != IPPROTO_TCP ||
        tcp->tcpsi_state != TSI_S_LISTEN || ntohs((uint16_t)ip->insi_lport) != port ||
        ip->insi_laddr.ina_46.i46a_addr4.s_addr != htonl(INADDR_LOOPBACK)) return NO;
    *generation = ip->insi_gencnt;
    return YES;
}

static BOOL findListener(Listener *owner) {
    int bytes = proc_pidinfo(owner->pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (bytes <= 0 || bytes > 1024 * 1024) return NO;
    struct proc_fdinfo *list = malloc((size_t)bytes);
    if (!list) return NO;
    int used = proc_pidinfo(owner->pid, PROC_PIDLISTFDS, 0, list, bytes);
    BOOL found = NO;
    if (used > 0 && used <= bytes) {
        for (size_t i = 0; i < (size_t)used / sizeof(*list); ++i) {
            if (list[i].proc_fdtype == PROX_FDTYPE_SOCKET &&
                socketMatches(owner->pid, list[i].proc_fd, owner->port, &owner->generation)) {
                owner->fd = list[i].proc_fd;
                found = YES;
                break;
            }
        }
    }
    free(list);
    return found;
}

// Pin the inspected file descriptor and socket generation. Reconnects require
// a fresh check even if the kernel happens to reuse a port or process ID.
static BOOL stillListening(const Listener *owner) {
    struct proc_bsdinfo info;
    uint64_t generation;
    return childInfo(owner, &info) && info.pbi_start_tvsec == owner->seconds &&
        info.pbi_start_tvusec == owner->micros &&
        socketMatches(owner->pid, owner->fd, owner->port, &generation) && generation == owner->generation;
}

int IRSProxyOwnerAlive(void) {
    return current.pid != 0 && stillListening(&current);
}

void IRSProxyOwnerForget(void) {
    current = (Listener){0};
}

int IRSProxyOwnerValid(int port, int enginePID, int clientPID, unsigned int uid) {
    if (current.pid || port < 1024 || port > 65535 || enginePID <= 1 || clientPID <= 1 ||
        enginePID == clientPID || uid == 0) return 0;
    Listener candidate = {.pid = enginePID, .parent = clientPID, .uid = uid, .port = port};
    struct proc_bsdinfo info;
    if (!childInfo(&candidate, &info)) return 0;
    candidate.seconds = info.pbi_start_tvsec;
    candidate.micros = info.pbi_start_tvusec;
    if (!bundledChild(&candidate) || !signedCore(enginePID) || !findListener(&candidate) ||
        !stillListening(&candidate)) return 0;
    current = candidate;
    return 1;
}

#ifdef IRS_PROXY_OWNER_TEST
// Exercise the real Darwin descriptor layout without touching network settings.
int main(void) {
    if (IRSProxyOwnerAlive() || IRSProxyOwnerValid(18080, getpid(), getppid(), 0) ||
        IRSProxyOwnerValid(1023, getpid(), getppid(), getuid())) return 1;
    int fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    struct sockaddr_in local = {.sin_len = sizeof(local), .sin_family = AF_INET,
        .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t len = sizeof(local);
    if (fd < 0 || bind(fd, (struct sockaddr *)&local, len) || listen(fd, 1) ||
        getsockname(fd, (struct sockaddr *)&local, &len)) return 1;
    Listener test = {.pid = getpid(), .parent = getppid(), .uid = getuid(), .port = ntohs(local.sin_port)};
    struct proc_bsdinfo info;
    if (!childInfo(&test, &info) || !findListener(&test) || test.fd != fd) return 1;
    test.seconds = info.pbi_start_tvsec;
    test.micros = info.pbi_start_tvusec;
    current = test;
    if (!IRSProxyOwnerAlive()) return 1;
    current.generation++;
    if (IRSProxyOwnerAlive()) return 1;
    current = test;
    current.micros++;
    if (IRSProxyOwnerAlive()) return 1;
    current = test;
    if (close(fd) || IRSProxyOwnerAlive()) return 1;
    IRSProxyOwnerForget();
    return IRSProxyOwnerAlive();
}
#endif
