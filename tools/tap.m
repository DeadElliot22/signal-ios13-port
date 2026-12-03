// tap — minimal HID injector for jailbroken iOS 13 (runs as root over SSH).
// usage: tap <x> <y> [count]   tap at pixel coordinates
//        tap wake              tap screen centre (wakes a sleeping display)
// Private API is resolved by symbol so no private headers/SDK tweaks are needed.
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <mach/mach_time.h>
#import <dlfcn.h>

typedef void *IOHIDEventRef;
typedef void *IOHIDEventSystemClientRef;

typedef IOHIDEventRef (*CreateFingerFn)(CFAllocatorRef, uint64_t, uint32_t, uint32_t,
                                        uint32_t, uint32_t, uint32_t, double, double,
                                        double, double, double, double, Boolean,
                                        Boolean, uint32_t);
typedef IOHIDEventSystemClientRef (*ClientCreateFn)(CFAllocatorRef);
typedef void (*DispatchFn)(IOHIDEventSystemClientRef, IOHIDEventRef);

static CreateFingerFn createFinger;
static ClientCreateFn clientCreate;
static DispatchFn dispatch;

static void sendTap(IOHIDEventSystemClientRef client, CGPoint p, CGSize size) {
    double x = p.x / size.width;
    double y = p.y / size.height;
    // mask 3 = kIOHIDDigitizerEventRange | kIOHIDDigitizerEventTouch
    IOHIDEventRef down = createFinger(kCFAllocatorDefault, mach_absolute_time(), 2, 1, 1, 3, 0,
                                      x, y, 0, 0, 0, 0, 1, 1, 0);
    dispatch(client, down);
    usleep(60000);
    IOHIDEventRef up = createFinger(kCFAllocatorDefault, mach_absolute_time(), 2, 1, 1, 3, 0,
                                    x, y, 0, 0, 0, 0, 1, 0, 0);
    dispatch(client, up);
    usleep(120000);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
        if (!iokit) { printf("cannot load IOKit\n"); return 1; }
        createFinger = (CreateFingerFn)dlsym(iokit, "IOHIDEventCreateDigitizerFingerEvent");
        clientCreate = (ClientCreateFn)dlsym(iokit, "IOHIDEventSystemClientCreate");
        dispatch = (DispatchFn)dlsym(iokit, "IOHIDEventSystemClientDispatchEvent");
        if (!createFinger || !clientCreate || !dispatch) { printf("missing symbols\n"); return 1; }

        IOHIDEventSystemClientRef client = clientCreate(kCFAllocatorDefault);
        if (!client) { printf("no client\n"); return 1; }

        CGSize size = [UIScreen mainScreen].bounds.size;
        CGPoint p;
        int count = 1;

        if (argc >= 2 && strcmp(argv[1], "wake") == 0) {
            p = CGPointMake(size.width / 2.0, size.height / 3.0);
        } else if (argc >= 3) {
            p = CGPointMake(atof(argv[1]), atof(argv[2]));
            if (argc >= 4) count = atoi(argv[3]);
        } else {
            printf("usage: tap <x> <y> [n] | tap wake\n");
            return 2;
        }

        for (int i = 0; i < count; i++) sendTap(client, p, size);
        fprintf(stderr, "touched %.0f,%.0f x%d (screen %.0fx%.0f)\n",
                p.x, p.y, count, size.width, size.height);
    }
    return 0;
}