// Signal iOS 13 port - call waker (jailbreak only).
//
// Current Signal-Server sends no VoIP pushes, and before iOS 14.5 the notification service
// extension cannot hand an incoming call to CallKit itself. So the NSE stores the call offer
// for the main app (CallMessageRelay) and posts the Darwin notification below. This root
// daemon then starts Signal in the background (no unlock, no foreground), and the main app
// rings through CallKit on the lock screen.
//
// Built by CI into Signal.app/PortHelpers/signalcallwaker; postinst installs it as a
// LaunchDaemon. Log: /var/mobile/Library/Logs/signalcallwaker.log
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <notify.h>
#include <signal.h>
#include <string.h>
#include <unistd.h>

#define BUNDLE_ID "org.whispersystems.signal"
#define WAKE_NOTIFICATION "org.whispersystems.signal.port.callrelay"
#define APP_GROUP "group.org.whispersystems.signal.group"
#define LOG_PATH "/var/mobile/Library/Logs/signalcallwaker.log"

// libproc isn't in the iOS SDK headers; the functions are in libSystem.
extern int proc_listallpids(void *buffer, int buffersize);
extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

static void logLine(NSString *line) {
    NSString *stamped = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], line];
    FILE *f = fopen(LOG_PATH, "a");
    if (f) {
        fputs(stamped.UTF8String, f);
        fclose(f);
    }
}

static NSString *appGroupPath(void) {
    static NSString *cached;
    if (cached) {
        return cached;
    }
    NSString *root = @"/var/mobile/Containers/Shared/AppGroup";
    for (NSString *dir in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:root error:nil]) {
        NSString *path = [root stringByAppendingPathComponent:dir];
        NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:
            [path stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"]];
        if ([meta[@"MCMMetadataIdentifier"] isEqualToString:@APP_GROUP]) {
            cached = path;
            return cached;
        }
    }
    return nil;
}

// The main app writes "active" / "background" to port-app-state, and touches port-call-ack when
// it receives the wake notification (PushRegistrationManager, PORT).
static NSString *groupFile(NSString *name) {
    NSString *group = appGroupPath();
    return group ? [group stringByAppendingPathComponent:name] : nil;
}

static BOOL isAppActive(void) {
    NSString *path = groupFile(@"port-app-state");
    NSString *state = path ? [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] : nil;
    return [state hasPrefix:@"active"];
}

static NSDate *ackDate(void) {
    NSString *path = groupFile(@"port-call-ack");
    return path ? [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil].fileModificationDate : nil;
}

static pid_t signalPid(void) {
    int pids[4096];
    int bytes = proc_listallpids(pids, sizeof(pids));
    int count = bytes / (int)sizeof(int);
    char path[4096];
    for (int i = 0; i < count; i++) {
        memset(path, 0, sizeof(path));
        if (proc_pidpath(pids[i], path, sizeof(path)) <= 0) {
            continue;
        }
        size_t len = strlen(path);
        const char *suffix = "/Signal.app/Signal";
        size_t slen = strlen(suffix);
        if (len >= slen && strcmp(path + len - slen, suffix) == 0) {
            return pids[i];
        }
    }
    return 0;
}

static int launchSuspended(void) {
    void *sbs = dlopen("/System/Library/PrivateFrameworks/SpringBoardServices.framework/SpringBoardServices", RTLD_LAZY);
    int (*launch)(CFStringRef, Boolean) = sbs ? (int (*)(CFStringRef, Boolean))dlsym(sbs, "SBSLaunchApplicationWithIdentifier") : NULL;
    if (!launch) {
        logLine(@"SBSLaunchApplicationWithIdentifier not found");
        return -1;
    }
    return launch(CFSTR(BUNDLE_ID), true);
}

static void wake(void) {
    NSDate *notified = [NSDate dateWithTimeIntervalSinceNow:-0.5];
    pid_t pid = signalPid();
    if (pid > 0 && isAppActive()) {
        logLine(@"wake: app is in the foreground, nothing to do");
        return;
    }
    // A process that is running (e.g. in a call) handles the notification itself and acks it.
    if (pid > 0) {
        for (int i = 0; i < 20; i++) {
            usleep(100 * 1000);
            NSDate *ack = ackDate();
            if (ack && [ack compare:notified] == NSOrderedDescending) {
                logLine(@"wake: running app acknowledged");
                return;
            }
        }
    }
    // Otherwise it's suspended (or not running): start a fresh process in the background.
    pid = signalPid();
    if (pid > 0) {
        kill(pid, SIGKILL);
        for (int i = 0; i < 20 && signalPid() > 0; i++) {
            usleep(50 * 1000);
        }
    }
    int result = launchSuspended();
    logLine([NSString stringWithFormat:@"wake: killed=%d launch result=%d pid now=%d", pid, result, signalPid()]);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc > 1 && strcmp(argv[1], "--wake") == 0) {
            wake();
            return 0;
        }
        logLine(@"started");
        int token;
        notify_register_dispatch(WAKE_NOTIFICATION, &token, dispatch_get_main_queue(), ^(int t) {
            wake();
        });
        dispatch_main();
    }
}
