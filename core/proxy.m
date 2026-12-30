// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#import <Security/Authorization.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <poll.h>
#import <signal.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import <errno.h>

static volatile sig_atomic_t stopping = 0;
static void stopSignal(int sig) { stopping = 1; }

static NSString *primaryService(void) {
    for (NSString *family in @[@"IPv4", @"IPv6"]) {
        NSString *key = [@"State:/Network/Global/" stringByAppendingString:family];
        NSDictionary *state = CFBridgingRelease(SCDynamicStoreCopyValue(NULL, (__bridge CFStringRef)key));
        NSString *service = state[@"PrimaryService"];
        if ([service isKindOfClass:NSString.class] && service.length) return service;
    }
    return nil;
}

static NSArray *groups(void) {
    return @[@[@"HTTPEnable", @"HTTPProxy", @"HTTPPort"],
             @[@"HTTPSEnable", @"HTTPSProxy", @"HTTPSPort"],
             @[@"SOCKSEnable", @"SOCKSProxy", @"SOCKSPort"]];
}

static BOOL matches(NSDictionary *settings, NSArray *keys, NSNumber *port) {
    return [settings[keys[0]] boolValue] && [settings[keys[1]] isEqual:@"127.0.0.1"] &&
        [settings[keys[2]] isEqual:port];
}

static BOOL inUse(NSDictionary *settings) {
    if ([settings[@"ProxyAutoConfigEnable"] boolValue] ||
        [settings[@"ProxyAutoDiscoveryEnable"] boolValue]) return YES;
    for (NSArray *keys in groups()) if ([settings[keys[0]] boolValue]) return YES;
    return NO;
}

static BOOL applyRecord(NSMutableDictionary *settings, NSDictionary *record, BOOL restore) {
    NSNumber *port = record[@"port"];
    NSDictionary *old = record[@"previous"];
    if (![port isKindOfClass:NSNumber.class] || port.integerValue < 1024 ||
        port.integerValue > 65535 || ![old isKindOfClass:NSDictionary.class]) return NO;
    if (!restore && inUse(settings)) return NO;
    for (NSArray *keys in groups()) {
        if (restore) {
            // A user, MDM or another proxy may have edited one of the groups.
            // Never replace settings which no longer belong to this session.
            if (!matches(settings, keys, port)) continue;
            if ([old[keys[0]] boolValue]) return NO;
            for (NSString *key in keys) settings[key] = old[key];
        } else {
            settings[keys[0]] = @1;
            settings[keys[1]] = @"127.0.0.1";
            settings[keys[2]] = port;
        }
    }
    return YES;
}

static BOOL savePreferences(SCPreferencesRef prefs, NSString *journal, NSNumber *requested) {
    BOOL restore = requested == nil;
    NSDictionary *record = restore ? [NSDictionary dictionaryWithContentsOfFile:journal] : nil;
    NSString *serviceID = restore ? record[@"service"] : primaryService();
    if (![serviceID isKindOfClass:NSString.class] || !serviceID.length) return NO;
    SCNetworkServiceRef service = SCNetworkServiceCopy(prefs, (__bridge CFStringRef)serviceID);
    if (!service) return NO;
    SCNetworkProtocolRef proto = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeProxies);
    CFRelease(service);
    if (!proto) return NO;
    @try {
        NSDictionary *current = (__bridge NSDictionary *)SCNetworkProtocolGetConfiguration(proto) ?: @{};
        NSMutableDictionary *next = current.mutableCopy;
        if (!restore) {
            NSDictionary *effective = CFBridgingRelease(SCDynamicStoreCopyProxies(NULL));
            if (inUse(current) || inUse(effective) || !SCNetworkProtocolGetEnabled(proto)) return NO;
            NSMutableDictionary *previous = [NSMutableDictionary dictionary];
            for (NSArray *keys in groups()) {
                for (NSString *key in keys) previous[key] = current[key];
            }
            record = @{@"port": requested, @"service": serviceID, @"previous": previous};
            // Save before committing any change. An interrupted launch can be
            // recovered without persisting server credentials or a user secret.
            if (![record writeToFile:journal atomically:YES]) return NO;
        }
        if (!applyRecord(next, record, restore)) return NO;
        if (![current isEqual:next] &&
            (!SCNetworkProtocolSetConfiguration(proto, (__bridge CFDictionaryRef)next) ||
             !SCPreferencesCommitChanges(prefs))) return NO;
        if (!SCPreferencesApplyChanges(prefs)) return NO;
        if (restore && unlink(journal.fileSystemRepresentation) != 0) return NO;
        return YES;
    } @finally {
        CFRelease(proto);
    }
}

static BOOL update(AuthorizationRef auth, NSString *journal, NSNumber *port) {
    if (!port && ![NSFileManager.defaultManager fileExistsAtPath:journal]) return YES;
    SCPreferencesRef prefs = SCPreferencesCreateWithAuthorization(NULL, CFSTR("IRSPEEDY"), NULL, auth);
    if (!prefs) return NO;
    BOOL ok = NO;
    if (SCPreferencesLock(prefs, TRUE)) {
        ok = savePreferences(prefs, journal, port);
        SCPreferencesUnlock(prefs);
    }
    CFRelease(prefs);
    return ok;
}

// A single private pipe from the running app accepts only a loopback port
// or STOP. A partial command must not strand the proxy on a dead listener.
static int readLeaseCommand(int input) {
    char line[6];
    int count = 0;
    struct pollfd source = { .fd = input, .events = POLLIN };
    while (!stopping) {
        int ready = poll(&source, 1, 1000);
        if (ready < 0 && errno == EINTR) continue;
        if (!ready && !count) continue;
        char ch;
        if (ready <= 0 || read(input, &ch, 1) != 1) return -1;
        if (ch == '\n') {
            line[count] = 0;
            if (!strcmp(line, "STOP")) return 0;
            if (count < 4 || line[0] == '0') return -1;
            int port = 0;
            for (int i = 0; i < count; ++i) {
                if (line[i] < '0' || line[i] > '9') return -1;
                port = port * 10 + line[i] - '0';
            }
            return port >= 1024 && port <= 65535 ? port : -1;
        }
        if (!ch || count == 5) return -1;
        line[count++] = ch;
    }
    return -1;
}

static BOOL replyToApp(const char *text) {
    return puts(text) >= 0 && fflush(stdout) == 0;
}

static int supervise(AuthorizationRef auth, NSString *journal, int port, BOOL session) {
    if (!update(auth, journal, nil)) return 1;
    if (port == 0) return 0;
    BOOL connected = update(auth, journal, @(port));
    BOOL reported = NO, released = NO;
    if (connected) {
        NSString *original = [NSDictionary dictionaryWithContentsOfFile:journal][@"service"];
        int attempts = 0;
        struct pollfd input = { .fd = STDIN_FILENO, .events = POLLIN };
        while (!stopping) {
            @autoreleasepool {
                BOOL active = [original isEqual:primaryService()];
                NSDictionary *effective = CFBridgingRelease(SCDynamicStoreCopyProxies(NULL));
                for (NSArray *keys in groups()) active &= matches(effective, keys, @(port));
                if (!active && (reported || ++attempts > 40)) break;
                if (active && !reported) {
                    if (!replyToApp("READY")) break;
                    reported = YES;
                }
            }
            int result = poll(&input, 1, reported ? 1000 : 100);
            if (result > 0) {
                released = session && reported && readLeaseCommand(STDIN_FILENO) == 0;
                break;
            }
            if (result < 0 && errno != EINTR) break;
        }
    }
    // Normal disconnect, parent crash, signal and failed activation all go
    // through the same restoration path. Keep a journal on failed restoration.
    BOOL restored = update(auth, journal, nil);
    return restored && reported && (!session || released) ? 0 : 1;
}

static int selfTest(void) {
    int channel[2];
    const char commands[] = "1024\nSTOP\n65535\nSTOP\n1023\n65536\n-1024\n";
    if (pipe(channel) || write(channel[1], commands, sizeof(commands)-1) != sizeof(commands)-1) return 1;
    close(channel[1]);
    int expected[] = {1024, 0, 65535, 0, -1, -1, -1, -1};
    for (int i = 0; i < 8; ++i) if (readLeaseCommand(channel[0]) != expected[i]) return 1;
    close(channel[0]);
    NSDictionary *original = @{@"HTTPEnable": @0, @"HTTPPort": @8888, @"HTTPProxy": @"prior"};
    NSMutableDictionary *settings = original.mutableCopy;
    NSDictionary *record = @{@"previous": original, @"port": @18080};
    if (!applyRecord(settings, record, NO) || !inUse(settings)) return 1;
    if (applyRecord(settings, record, NO)) return 1;
    if (!applyRecord(settings, record, YES) || ![settings isEqual:original]) return 1;
    if (!applyRecord(settings, record, NO)) return 1;
    settings[@"HTTPSProxy"] = @"user-edited";
    if (!applyRecord(settings, record, YES)) return 1;
    return [settings[@"HTTPSProxy"] isEqual:@"user-edited"] && [settings[@"HTTPProxy"] isEqual:@"prior"] ? 0 : 1;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2 || geteuid() == 0) return 1;
        if (strcmp(argv[1], "--self-test") == 0) return selfTest();
        BOOL session = !strcmp(argv[1], "--session");
        int port = 0;
        if (!session && strcmp(argv[1], "--recover") != 0) {
            char *end = NULL;
            long number = strtol(argv[1], &end, 10);
            if (*end || number < 1024 || number > 65535) return 1;
            port = (int)number;
        }
        signal(SIGPIPE, SIG_IGN);
        signal(SIGTERM, stopSignal);
        signal(SIGINT, stopSignal);
        signal(SIGHUP, stopSignal);
        umask(0077);
        NSString *folder = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/IRSPEEDY"];
        if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES
                attributes:nil error:nil]) return 1;
        NSString *journal = [folder stringByAppendingPathComponent:@"proxy-lease.plist"];
        NSString *path = [folder stringByAppendingPathComponent:@"proxy-lease.lock"];
        int fd = open(path.fileSystemRepresentation, O_RDWR | O_CREAT | O_NOFOLLOW, 0600);
        if (fd < 0) return 1;
        AuthorizationRef auth = NULL;
        if (AuthorizationCreate(NULL, kAuthorizationEmptyEnvironment, kAuthorizationFlagDefaults, &auth)
                != errAuthorizationSuccess) return 1;
        // Keep only this app session's AuthorizationRef. macOS remains in
        // charge of prompting if its rights expire. Never keep a preferences
        // lock or a system proxy enabled between acknowledged connections.
        int result = 0;
        while (!stopping) {
            @autoreleasepool {
                if (session) {
                    port = readLeaseCommand(STDIN_FILENO);
                    if (port <= 0 || stopping) break;
                }
                if (flock(fd, LOCK_EX | LOCK_NB) != 0) { result = 1; break; }
                result = supervise(auth, journal, port, session);
                if (flock(fd, LOCK_UN) != 0) { result = 1; break; }
                if (result || !session || stopping || !replyToApp("IDLE")) break;
            }
        }
        AuthorizationFree(auth, kAuthorizationFlagDefaults);
        close(fd);
        return result;
    }
}
