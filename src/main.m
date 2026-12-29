#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/graphics/IOGraphicsTypes.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <math.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/file.h>
#import <unistd.h>

#include "embedded_edid.h"

#ifndef B13PRO_VERSION
#define B13PRO_VERSION "1.0.0"
#endif

// Target display identifiers: Bigme B13 Pro / ICND 8001D0
static const uint32_t kTargetVendorID = 0x0e0f; // "CPO"
static const uint32_t kTargetModelID  = 0x1f41; // 8001
static NSString *const kTargetProductSubstr = @"ICND 8001D0";

// Default optimal parameters for Bigme B13 Pro (ICND 8001D0)
static const int    kDefaultPhysW   = 3200;
static const int    kDefaultPhysH   = 2400;
static const int    kDefaultLogW    = 1600;
static const int    kDefaultLogH    = 1200;
static const int    kDefaultSizeCmW = 27;
static const int    kDefaultSizeCmH = 20;
static const double kDefaultHz      = 60.0;
static const double kHzTolerance    = 1.5;

// Timing, lock & retry constants
static const double kRunLoopStepSec         = 0.25;
static const double kLockWaitTimeoutSec     = 15.0;
static const double kLockPollIntervalSec    = 0.25;
static const double kCGDisplayWaitSec       = 6.0;
static const double kHpdInitialWaitSec      = 3.5;
static const double kHpdPollIntervalSec     = 0.5;
static const int    kHpdStableTicksRequired = 6;  // 6 * 0.5s = 3.0s continuous stability
static const int    kHpdMaxPollTicks        = 36; // 36 * 0.5s = 18.0s timeout
static const int    kMaxEDIDInjectAttempts  = 2;
static const double kEdidStickWaitSec       = 5.0;
static const double kEdidRetryCooldownSec   = 4.0;
static const double kModeSwitchSettleSec    = 0.75;

// Private Apple Silicon DCP IOAVService symbols (loaded lazily via dlopen/dlsym)
typedef CFTypeRef IOAVServiceRef;
typedef IOAVServiceRef (*fn_IOAVServiceCreateWithService)(CFAllocatorRef, io_service_t);
typedef IOReturn (*fn_IOAVServiceCopyEDID)(IOAVServiceRef, CFDataRef *);
typedef IOReturn (*fn_IOAVServiceSetVirtualEDIDMode)(IOAVServiceRef, uint32_t, CFDataRef);

typedef struct {
    fn_IOAVServiceCreateWithService createWithService;
    fn_IOAVServiceCopyEDID copyEDID;
    fn_IOAVServiceSetVirtualEDIDMode setVirtualEDIDMode;
    BOOL available;
} IOAVSymbols;

typedef struct {
    int preferredW;
    int preferredH;
    double preferredHz;
    int sizeCmW;
    int sizeCmH;
    BOOL expectsHDRPQ;
    int logicalW;
    int logicalH;
    double logicalScale;
    BOOL strictLogicalMatch;
} EDIDExpectation;

typedef struct {
    BOOL online;
    CGDirectDisplayID displayID;
    int nativeW;
    int nativeH;
    int activeW;
    int activeH;
    int timingID;
    int sizeCmW;
    int sizeCmH;
    BOOL hdrPQ;
    int ditherState; // -1 unknown, 0 false, 1 true
    int logicalW;
    int logicalH;
    int pixelW;
    int pixelH;
    double refreshHz;
    int32_t currentModeID;
} DisplayTelemetry;

// MARK: - Helpers & Concurrency Lock

static void pumpRunLoopSeconds(double seconds) {
    if (seconds <= 0.0) return;
    double remaining = seconds;
    while (remaining > 0.0) {
        double step = remaining < kRunLoopStepSec ? remaining : kRunLoopStepSec;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, step, false);
        remaining -= step;
    }
}

static NSString *lockFilePath(void) {
    const char *tmp = getenv("TMPDIR");
    NSString *dir = (tmp && tmp[0] != '\0') ? [NSString stringWithUTF8String:tmp] : @"/tmp";
    return [dir stringByAppendingPathComponent:@"b13pro-ctl.lock"];
}

// Acquire an advisory exclusive lock via flock(2).
// Note: We intentionally do NOT unlink the lock file on release so concurrent callers
// always synchronize on the same inode; the kernel automatically releases the lock on exit/crash.
static int acquireInstanceLock(void) {
    NSString *path = lockFilePath();
    int fd = open([path fileSystemRepresentation], O_CREAT | O_RDWR, 0600);
    if (fd < 0) {
        fprintf(stderr, "[ERROR] Could not open lock file '%s': %s\n",
                [path UTF8String], strerror(errno));
        return -1;
    }

    double waited = 0.0;
    while (flock(fd, LOCK_EX | LOCK_NB) != 0) {
        if (errno == EINTR) continue;
        if (errno != EWOULDBLOCK) {
            fprintf(stderr, "[ERROR] Failed to acquire lock '%s': %s\n",
                    [path UTF8String], strerror(errno));
            close(fd);
            return -1;
        }
        if (waited >= kLockWaitTimeoutSec) {
            fprintf(stderr, "[ERROR] Another b13pro-ctl instance is already running (lock: %s).\n",
                    [path UTF8String]);
            close(fd);
            return -1;
        }
        pumpRunLoopSeconds(kLockPollIntervalSec);
        waited += kLockPollIntervalSec;
    }

    if (ftruncate(fd, 0) == 0) {
        (void)lseek(fd, 0, SEEK_SET);
        (void)dprintf(fd, "%d\n", (int)getpid());
    }
    return fd;
}

static void releaseInstanceLock(int fd) {
    if (fd >= 0) {
        (void)flock(fd, LOCK_UN);
        close(fd);
    }
}

static EDIDExpectation defaultExpectation(void) {
    EDIDExpectation exp = {0};
    exp.preferredW = kDefaultPhysW;
    exp.preferredH = kDefaultPhysH;
    exp.preferredHz = kDefaultHz;
    exp.sizeCmW = kDefaultSizeCmW;
    exp.sizeCmH = kDefaultSizeCmH;
    exp.expectsHDRPQ = NO;
    exp.logicalW = kDefaultLogW;
    exp.logicalH = kDefaultLogH;
    exp.logicalScale = 2.0;
    exp.strictLogicalMatch = YES;
    return exp;
}

static BOOL readIOIntProperty(io_service_t svc, CFStringRef key, int *outVal) {
    if (svc == IO_OBJECT_NULL || !key || !outVal) return NO;
    CFTypeRef ref = IORegistryEntryCreateCFProperty(svc, key, kCFAllocatorDefault, 0);
    if (!ref) return NO;
    BOOL ok = NO;
    if (CFGetTypeID(ref) == CFNumberGetTypeID()) {
        ok = CFNumberGetValue((CFNumberRef)ref, kCFNumberIntType, outVal);
    }
    CFRelease(ref);
    return ok;
}

static int readIOBoolProperty(io_service_t svc, CFStringRef key) {
    if (svc == IO_OBJECT_NULL || !key) return -1;
    CFTypeRef ref = IORegistryEntryCreateCFProperty(svc, key, kCFAllocatorDefault, 0);
    if (!ref) return -1;
    int state = -1;
    CFTypeID tid = CFGetTypeID(ref);
    if (tid == CFBooleanGetTypeID()) {
        state = CFBooleanGetValue((CFBooleanRef)ref) ? 1 : 0;
    } else if (tid == CFNumberGetTypeID()) {
        int val = 0;
        if (CFNumberGetValue((CFNumberRef)ref, kCFNumberIntType, &val)) {
            state = (val != 0) ? 1 : 0;
        }
    }
    CFRelease(ref);
    return state;
}

static NSDictionary *dictSubdictionary(NSDictionary *dict, NSString *key) {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    id val = dict[key];
    return [val isKindOfClass:[NSDictionary class]] ? (NSDictionary *)val : nil;
}

static NSString *dictString(NSDictionary *dict, NSString *key) {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    id val = dict[key];
    return [val isKindOfClass:[NSString class]] ? (NSString *)val : nil;
}

static int dictInt(NSDictionary *dict, NSString *key, int fallback) {
    if (![dict isKindOfClass:[NSDictionary class]]) return fallback;
    id val = dict[key];
    return [val isKindOfClass:[NSNumber class]] ? [(NSNumber *)val intValue] : fallback;
}

static uint32_t dictUInt32(NSDictionary *dict, NSString *key, uint32_t fallback) {
    if (![dict isKindOfClass:[NSDictionary class]]) return fallback;
    id val = dict[key];
    return [val isKindOfClass:[NSNumber class]] ? [(NSNumber *)val unsignedIntValue] : fallback;
}

static BOOL dictBool(NSDictionary *dict, NSString *key, BOOL fallback) {
    if (![dict isKindOfClass:[NSDictionary class]]) return fallback;
    id val = dict[key];
    return [val isKindOfClass:[NSNumber class]] ? [(NSNumber *)val boolValue] : fallback;
}

static const IOAVSymbols *getIOAVSymbols(void) {
    static IOAVSymbols syms;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
#if defined(__arm64__) || defined(__aarch64__)
        void *h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (h) {
            syms.createWithService = (fn_IOAVServiceCreateWithService)dlsym(h, "IOAVServiceCreateWithService");
            syms.copyEDID = (fn_IOAVServiceCopyEDID)dlsym(h, "IOAVServiceCopyEDID");
            syms.setVirtualEDIDMode = (fn_IOAVServiceSetVirtualEDIDMode)dlsym(h, "IOAVServiceSetVirtualEDIDMode");
            syms.available = (syms.createWithService && syms.copyEDID && syms.setVirtualEDIDMode);
        }
#else
        syms.available = NO;
#endif
    });
    return &syms;
}

static BOOL ensureIOAVSymbolsOrLog(const IOAVSymbols **outSyms) {
    const IOAVSymbols *syms = getIOAVSymbols();
    if (!syms->available) {
#if !defined(__arm64__) && !defined(__aarch64__)
        fprintf(stderr, "[ERROR] b13pro-ctl requires an Apple Silicon (arm64) Mac.\n");
#else
        fprintf(stderr, "[ERROR] Failed to resolve Apple Silicon IOAVService symbols from IOKit.\n");
#endif
        return NO;
    }
    if (outSyms) *outSyms = syms;
    return YES;
}

// MARK: - EDID Validation & Parsing

static BOOL parseAndValidateEDID(NSData *edidData, EDIDExpectation *outExp, NSString **outErr) {
    if (!edidData) {
        if (outErr) *outErr = @"Could not read EDID data.";
        return NO;
    }
    NSUInteger len = edidData.length;
    if (len != 128 && len != 256) {
        if (outErr) *outErr = [NSString stringWithFormat:@"Expected 128 or 256 bytes, got %lu bytes.", (unsigned long)len];
        return NO;
    }

    const uint8_t *b = (const uint8_t *)edidData.bytes;
    static const uint8_t kHeader[8] = {0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00};
    if (memcmp(b, kHeader, sizeof(kHeader)) != 0) {
        if (outErr) *outErr = @"Invalid VESA EDID header (expected 00 FF FF FF FF FF FF 00).";
        return NO;
    }

    uint8_t extCount = b[126];
    if ((NSUInteger)(1 + extCount) * 128 != len) {
        if (outErr) {
            *outErr = [NSString stringWithFormat:@"EDID extension block count (%u) does not match length (%lu).",
                       extCount, (unsigned long)len];
        }
        return NO;
    }

    for (NSUInteger blk = 0; blk < len / 128; blk++) {
        uint32_t sum = 0;
        const uint8_t *p = b + blk * 128;
        for (int i = 0; i < 128; i++) sum += p[i];
        if ((sum & 0xFF) != 0) {
            if (outErr) *outErr = [NSString stringWithFormat:@"Invalid VESA checksum in EDID block %lu.", (unsigned long)blk];
            return NO;
        }
    }

    // Parse DTD[0] (Preferred / Native Timing at bytes 54..71)
    const uint8_t *d = b + 54;
    uint64_t pclkHz = ((uint64_t)d[0] | ((uint64_t)d[1] << 8)) * 10000ULL;
    if (pclkHz == 0) {
        if (outErr) *outErr = @"EDID DTD[0] does not contain a valid preferred pixel timing.";
        return NO;
    }
    int ha = d[2] | ((d[4] & 0xF0) << 4);
    int hb = d[3] | ((d[4] & 0x0F) << 8);
    int va = d[5] | ((d[7] & 0xF0) << 4);
    int vb = d[6] | ((d[7] & 0x0F) << 8);
    if (ha <= 0 || va <= 0 || (ha + hb) <= 0 || (va + vb) <= 0) {
        if (outErr) *outErr = @"EDID DTD[0] has invalid active/blanking dimensions.";
        return NO;
    }

    EDIDExpectation exp = {0};
    exp.preferredW = ha;
    exp.preferredH = va;
    exp.preferredHz = (double)pclkHz / ((double)(ha + hb) * (double)(va + vb));
    exp.sizeCmW = b[21];
    exp.sizeCmH = b[22];
    exp.expectsHDRPQ = NO;

    // Inspect CTA-861 Block 1 for HDR Static Metadata (ext tag 6)
    if (len >= 256 && b[128] == 0x02) {
        const uint8_t *b1 = b + 128;
        int dtdOff = b1[2];
        if (dtdOff >= 4 && dtdOff <= 127) {
            int pos = 4;
            while (pos < dtdOff) {
                uint8_t hdr = b1[pos];
                int tag = (hdr >> 5) & 0x7;
                int blkLen = hdr & 0x1F;
                if (pos + 1 + blkLen > dtdOff) break;
                if (tag == 7 && blkLen >= 1 && b1[pos + 1] == 6) {
                    exp.expectsHDRPQ = YES;
                }
                pos += 1 + blkLen;
            }
        }
    }

    if (exp.preferredW == kDefaultPhysW && exp.preferredH == kDefaultPhysH) {
        exp.logicalW = kDefaultLogW;
        exp.logicalH = kDefaultLogH;
        exp.logicalScale = 2.0;
        exp.strictLogicalMatch = YES;
    } else if (exp.preferredW >= 2560 && (exp.preferredW % 2 == 0) && (exp.preferredH % 2 == 0)) {
        exp.logicalW = exp.preferredW / 2;
        exp.logicalH = exp.preferredH / 2;
        exp.logicalScale = 2.0;
        exp.strictLogicalMatch = NO;
    } else {
        exp.logicalW = exp.preferredW;
        exp.logicalH = exp.preferredH;
        exp.logicalScale = 1.0;
        exp.strictLogicalMatch = NO;
    }

    if (outExp) *outExp = exp;
    return YES;
}

// MARK: - Display Discovery & Telemetry

static CGDirectDisplayID findTargetCGDisplay(void) {
    uint32_t count = 0;
    if (CGGetActiveDisplayList(0, NULL, &count) != kCGErrorSuccess || count == 0) {
        return kCGNullDirectDisplay;
    }
    CGDirectDisplayID displays[32];
    if (count > 32) count = 32;
    if (CGGetActiveDisplayList(count, displays, &count) != kCGErrorSuccess) {
        return kCGNullDirectDisplay;
    }
    for (uint32_t i = 0; i < count; i++) {
        if (CGDisplayVendorNumber(displays[i]) == kTargetVendorID &&
            CGDisplayModelNumber(displays[i]) == kTargetModelID) {
            return displays[i];
        }
    }
    return kCGNullDirectDisplay;
}

static CGDirectDisplayID waitForCGDisplay(double timeoutSec) {
    double waited = 0.0;
    while (YES) {
        CGDirectDisplayID did = findTargetCGDisplay();
        if (did != kCGNullDirectDisplay) return did;
        if (waited >= timeoutSec) return kCGNullDirectDisplay;
        pumpRunLoopSeconds(kRunLoopStepSec);
        waited += kRunLoopStepSec;
    }
}

static io_service_t findTargetFramebufferService(void) {
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                     IOServiceMatching("IOMobileFramebufferShim"),
                                     &iter) != KERN_SUCCESS) {
        return IO_OBJECT_NULL;
    }
    io_service_t matched = IO_OBJECT_NULL;
    io_service_t svc;
    while ((svc = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        CFTypeRef daRef = IORegistryEntryCreateCFProperty(svc, CFSTR("DisplayAttributes"), kCFAllocatorDefault, 0);
        if (daRef && CFGetTypeID(daRef) == CFDictionaryGetTypeID()) {
            NSDictionary *da = (__bridge NSDictionary *)daRef;
            NSDictionary *pa = dictSubdictionary(da, @"ProductAttributes");
            NSString *prod = dictString(pa, @"ProductName");
            uint32_t vendor = dictUInt32(pa, @"LegacyManufacturerID", 0);
            uint32_t productID = dictUInt32(pa, @"ProductID", 0);
            BOOL nameMatch = (prod && [prod containsString:kTargetProductSubstr]);
            BOOL idMatch = (vendor == kTargetVendorID && productID == kTargetModelID);
            if (nameMatch || idMatch) {
                matched = svc; // transfer retain
                CFRelease(daRef);
                break;
            }
        }
        if (daRef) CFRelease(daRef);
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);
    return matched;
}

static IOAVServiceRef findTargetAVService(const IOAVSymbols *syms) {
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault,
                                     IOServiceMatching("DCPAVServiceProxy"),
                                     &iter) != KERN_SUCCESS) {
        return NULL;
    }
    IOAVServiceRef found = NULL;
    io_service_t svc;
    NSData *needle = [kTargetProductSubstr dataUsingEncoding:NSASCIIStringEncoding];
    while ((svc = IOIteratorNext(iter)) != IO_OBJECT_NULL) {
        IOAVServiceRef av = syms->createWithService(kCFAllocatorDefault, svc);
        IOObjectRelease(svc);
        if (!av) continue;
        CFDataRef edid = NULL;
        if (syms->copyEDID(av, &edid) == kIOReturnSuccess && edid) {
            NSData *d = (__bridge NSData *)edid;
            BOOL matched = NO;
            if ([d rangeOfData:needle options:0 range:NSMakeRange(0, d.length)].location != NSNotFound) {
                matched = YES;
            } else if (d.length >= 12) {
                const uint8_t *b = (const uint8_t *)d.bytes;
                uint16_t mfg = ((uint16_t)b[8] << 8) | b[9];
                uint16_t prod = (uint16_t)b[10] | ((uint16_t)b[11] << 8);
                if (mfg == kTargetVendorID && prod == kTargetModelID) {
                    matched = YES;
                }
            }
            CFRelease(edid);
            if (matched) {
                found = av;
                break;
            }
        }
        CFRelease(av);
    }
    IOObjectRelease(iter);
    return found;
}

static DisplayTelemetry collectTelemetry(void) {
    DisplayTelemetry t = {0};
    t.ditherState = -1;
    t.currentModeID = -1;

    io_service_t fb = findTargetFramebufferService();
    if (fb != IO_OBJECT_NULL) {
        t.online = YES;
        CFTypeRef daRef = IORegistryEntryCreateCFProperty(fb, CFSTR("DisplayAttributes"), kCFAllocatorDefault, 0);
        if (daRef && CFGetTypeID(daRef) == CFDictionaryGetTypeID()) {
            NSDictionary *da = (__bridge NSDictionary *)daRef;
            t.nativeW = dictInt(da, @"NativeFormatHorizontalPixels", 0);
            t.nativeH = dictInt(da, @"NativeFormatVerticalPixels", 0);
            t.sizeCmW = dictInt(da, @"MaxHorizontalImageSize", 0);
            t.sizeCmH = dictInt(da, @"MaxVerticalImageSize", 0);
            t.hdrPQ   = dictBool(da, @"SupportsPQEOTF", NO);
        }
        if (daRef) CFRelease(daRef);

        readIOIntProperty(fb, CFSTR("DisplayWidth"), &t.activeW);
        readIOIntProperty(fb, CFSTR("DisplayHeight"), &t.activeH);
        readIOIntProperty(fb, CFSTR("DPTimingModeId"), &t.timingID);
        t.ditherState = readIOBoolProperty(fb, CFSTR("enableDither"));
        IOObjectRelease(fb);
    }

    t.displayID = findTargetCGDisplay();
    if (t.displayID != kCGNullDirectDisplay) {
        CGDisplayModeRef cur = CGDisplayCopyDisplayMode(t.displayID);
        if (cur) {
            t.logicalW      = (int)CGDisplayModeGetWidth(cur);
            t.logicalH      = (int)CGDisplayModeGetHeight(cur);
            t.pixelW        = (int)CGDisplayModeGetPixelWidth(cur);
            t.pixelH        = (int)CGDisplayModeGetPixelHeight(cur);
            t.refreshHz     = CGDisplayModeGetRefreshRate(cur);
            t.currentModeID = CGDisplayModeGetIODisplayModeID(cur);
            CGDisplayModeRelease(cur);
        }
    }
    return t;
}

static BOOL isEDIDMatching(const DisplayTelemetry *t, const EDIDExpectation *exp) {
    if (!t->online) return NO;
    if (t->nativeW != exp->preferredW || t->nativeH != exp->preferredH) return NO;
    if (t->activeW != exp->preferredW || t->activeH != exp->preferredH) return NO;
    if (exp->sizeCmW > 0 && t->sizeCmW != exp->sizeCmW) return NO;
    if (exp->sizeCmH > 0 && t->sizeCmH != exp->sizeCmH) return NO;
    if (t->hdrPQ != exp->expectsHDRPQ) return NO;
    return YES;
}

static BOOL isResolutionMatching(const DisplayTelemetry *t, const EDIDExpectation *exp) {
    if (t->displayID == kCGNullDirectDisplay) return NO;
    int expectedPixelW = (int)llround((double)exp->logicalW * exp->logicalScale);
    int expectedPixelH = (int)llround((double)exp->logicalH * exp->logicalScale);
    BOOL dimsMatch = (t->logicalW == exp->logicalW && t->logicalH == exp->logicalH &&
                      t->pixelW == expectedPixelW && t->pixelH == expectedPixelH);
    BOOL hzMatch = (t->refreshHz <= 0.0 || fabs(t->refreshHz - exp->preferredHz) < kHzTolerance);
    return dimsMatch && hzMatch;
}

static BOOL isFullyOptimal(const DisplayTelemetry *t, const EDIDExpectation *exp) {
    if (!isEDIDMatching(t, exp)) return NO;
    if (exp->strictLogicalMatch && !isResolutionMatching(t, exp)) return NO;
    return (t->ditherState == 0);
}

// MARK: - Display Control (Public CoreGraphics & IOKit)

static BOOL setDitherEnabled(BOOL enable) {
    io_service_t fb = findTargetFramebufferService();
    if (fb == IO_OBJECT_NULL) return NO;
    kern_return_t kr = IORegistryEntrySetCFProperty(fb, CFSTR("enableDither"),
                                                    enable ? kCFBooleanTrue : kCFBooleanFalse);
    IOObjectRelease(fb);
    return (kr == KERN_SUCCESS);
}

static BOOL switchToMode(CGDirectDisplayID displayID,
                         size_t targetLogW,
                         size_t targetLogH,
                         double targetScale,
                         double targetHz) {
    if (displayID == kCGNullDirectDisplay) return NO;

    NSDictionary *opts = @{
        (__bridge NSString *)kCGDisplayShowDuplicateLowResolutionModes: @YES
    };
    CFArrayRef modes = CGDisplayCopyAllDisplayModes(displayID, (__bridge CFDictionaryRef)opts);
    if (!modes) return NO;

    size_t expectedPixelW = (size_t)llround((double)targetLogW * targetScale);
    size_t expectedPixelH = (size_t)llround((double)targetLogH * targetScale);

    CGDisplayModeRef bestMode = NULL;
    uint32_t bestScore = 0;

    CFIndex count = CFArrayGetCount(modes);
    for (CFIndex i = 0; i < count; i++) {
        CGDisplayModeRef m = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
        size_t w = CGDisplayModeGetWidth(m);
        size_t h = CGDisplayModeGetHeight(m);
        size_t pw = CGDisplayModeGetPixelWidth(m);
        size_t ph = CGDisplayModeGetPixelHeight(m);
        if (w != targetLogW || h != targetLogH || pw != expectedPixelW || ph != expectedPixelH) {
            continue;
        }

        uint32_t score = 1;
        double hz = CGDisplayModeGetRefreshRate(m);
        if (targetHz > 0.0 && fabs(hz - targetHz) < kHzTolerance) {
            score += 100;
        }
        uint32_t ioFlags = CGDisplayModeGetIOFlags(m);
        if (ioFlags & kDisplayModeNativeFlag)      score += 50;
        if (ioFlags & kDisplayModeDefaultFlag)     score += 20;
        if (CGDisplayModeIsUsableForDesktopGUI(m)) score += 15;
        if (ioFlags & kDisplayModeSafeFlag)        score += 10;

        if (score > bestScore) {
            bestScore = score;
            bestMode = m;
        }
    }

    if (!bestMode) {
        CFRelease(modes);
        return NO;
    }

    CGDisplayModeRetain(bestMode);
    CFRelease(modes);

    CGDisplayConfigRef cfg = NULL;
    CGError err = CGBeginDisplayConfiguration(&cfg);
    if (err != kCGErrorSuccess || !cfg) {
        CGDisplayModeRelease(bestMode);
        return NO;
    }
    err = CGConfigureDisplayWithDisplayMode(cfg, displayID, bestMode, NULL);
    CGDisplayModeRelease(bestMode);
    if (err != kCGErrorSuccess) {
        CGCancelDisplayConfiguration(cfg);
        return NO;
    }
    err = CGCompleteDisplayConfiguration(cfg, kCGConfigurePermanently);
    return (err == kCGErrorSuccess);
}

static BOOL ensurePhysicalTiming(int targetW, int targetH, double targetHz, BOOL logSteps) {
    DisplayTelemetry t = collectTelemetry();
    if (t.online && t.activeW == targetW && t.activeH == targetH) {
        if (logSteps) {
            printf("[STEP 1/4] Physical signal already at %dx%d; skipping HPD pre-switch.\n", targetW, targetH);
        }
        return YES;
    }

    CGDirectDisplayID did = (t.displayID != kCGNullDirectDisplay) ? t.displayID : waitForCGDisplay(kCGDisplayWaitSec);
    if (did == kCGNullDirectDisplay) {
        fprintf(stderr, "[ERROR] Display %s is online in IOKit, but CoreGraphics DisplayID did not appear.\n",
                [kTargetProductSubstr UTF8String]);
        return NO;
    }

    printf("[STEP 1/4] Switching physical signal from %dx%d to %dx%d (1x) to complete monitor HPD transition...\n",
           t.activeW, t.activeH, targetW, targetH);
    if (!switchToMode(did, (size_t)targetW, (size_t)targetH, 1.0, targetHz)) {
        fprintf(stderr, "[ERROR] Could not find or switch to %dx%d (1x) mode.\n", targetW, targetH);
        return NO;
    }

    // Initial wait so any ~2.5s HPD drop has already started before stability polling.
    pumpRunLoopSeconds(kHpdInitialWaitSec);

    int stableTicks = 0;
    for (int i = 0; i < kHpdMaxPollTicks; i++) {
        DisplayTelemetry cur = collectTelemetry();
        if (cur.online && cur.activeW == targetW && cur.activeH == targetH) {
            stableTicks++;
            if (stableTicks >= kHpdStableTicksRequired) {
                printf("[STEP 1/4] Monitor stabilized at %dx%d physical timing.\n", targetW, targetH);
                return YES;
            }
        } else {
            stableTicks = 0;
        }
        pumpRunLoopSeconds(kHpdPollIntervalSec);
    }

    fprintf(stderr, "[ERROR] Timed out waiting for monitor to stabilize at %dx%d physical timing.\n",
            targetW, targetH);
    return NO;
}

// MARK: - Output Formatting

static void printTelemetryText(const DisplayTelemetry *t, const EDIDExpectation *exp) {
    if (!t->online && t->displayID == kCGNullDirectDisplay) {
        printf("status=offline\n");
        printf("display=ICND 8001D0 (not connected)\n");
        return;
    }
    BOOL optimal = isFullyOptimal(t, exp);
    double scale = t->logicalW > 0 ? (double)t->pixelW / (double)t->logicalW : 0.0;
    printf("status=online\n");
    printf("display=ICND 8001D0 (DisplayID=%u, ModeID=%d)\n", t->displayID, t->currentModeID);
    printf("native_timing=%dx%d\n", t->nativeW, t->nativeH);
    printf("active_signal=%dx%d (DPTimingModeId=%d)\n", t->activeW, t->activeH, t->timingID);
    printf("logical_mode=%dx%d (pixel=%dx%d, scale=%.1fx, %.2fHz)\n",
           t->logicalW, t->logicalH, t->pixelW, t->pixelH, scale, t->refreshHz);
    printf("physical_size=%dx%dcm\n", t->sizeCmW, t->sizeCmH);
    printf("hdr_pq=%s\n", t->hdrPQ ? "true" : "false");
    printf("gpu_dither=%s\n", t->ditherState == 0 ? "false" : (t->ditherState == 1 ? "true" : "unknown"));
    printf("optimal=%s\n", optimal ? "yes" : "no");
}

static void printTelemetryJSON(const DisplayTelemetry *t, const EDIDExpectation *exp) {
    NSDictionary *payload = nil;
    if (!t->online && t->displayID == kCGNullDirectDisplay) {
        payload = @{
            @"status": @"offline",
            @"display": kTargetProductSubstr,
            @"connected": @NO,
            @"optimal": @NO
        };
    } else {
        double scale = t->logicalW > 0 ? (double)t->pixelW / (double)t->logicalW : 0.0;
        id ditherObj = (t->ditherState == 0) ? @NO : ((t->ditherState == 1) ? @YES : [NSNull null]);
        payload = @{
            @"status": @"online",
            @"display": kTargetProductSubstr,
            @"connected": @YES,
            @"display_id": @(t->displayID),
            @"mode_id": @(t->currentModeID),
            @"native_timing": @{@"width": @(t->nativeW), @"height": @(t->nativeH)},
            @"active_signal": @{
                @"width": @(t->activeW),
                @"height": @(t->activeH),
                @"dp_timing_mode_id": @(t->timingID)
            },
            @"logical_mode": @{
                @"width": @(t->logicalW),
                @"height": @(t->logicalH),
                @"pixel_width": @(t->pixelW),
                @"pixel_height": @(t->pixelH),
                @"scale": @(scale),
                @"refresh_hz": @(t->refreshHz)
            },
            @"physical_size_cm": @{@"width": @(t->sizeCmW), @"height": @(t->sizeCmH)},
            @"hdr_pq": @(t->hdrPQ),
            @"gpu_dither": ditherObj,
            @"optimal": @(isFullyOptimal(t, exp))
        };
    }

    NSError *err = nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:payload
                                                   options:(NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys)
                                                     error:&err];
    if (!json || err) {
        fprintf(stderr, "[ERROR] Failed to serialize JSON status: %s\n",
                err ? [err.localizedDescription UTF8String] : "unknown error");
        return;
    }
    fwrite(json.bytes, 1, json.length, stdout);
    fputc('\n', stdout);
}

// MARK: - Subcommands

static int cmdApply(NSString *customEdidPath, BOOL force) {
    const IOAVSymbols *syms = NULL;
    if (!ensureIOAVSymbolsOrLog(&syms)) return 1;

    NSData *edidData = nil;
    NSString *edidSourceDesc = nil;
    if (customEdidPath) {
        edidData = [NSData dataWithContentsOfFile:customEdidPath];
        edidSourceDesc = customEdidPath;
    } else {
        edidData = [NSData dataWithBytesNoCopy:(void *)kEmbeddedOptimizedEDID
                                        length:kEmbeddedOptimizedEDIDLen
                                  freeWhenDone:NO];
        edidSourceDesc = @"<embedded optimized EDID>";
    }

    EDIDExpectation exp = {0};
    NSString *edidErr = nil;
    if (!parseAndValidateEDID(edidData, &exp, &edidErr)) {
        fprintf(stderr, "[ERROR] Invalid EDID '%s': %s\n",
                [edidSourceDesc UTF8String], [edidErr UTF8String]);
        return 2;
    }

    DisplayTelemetry t = collectTelemetry();
    if (!t.online && t.displayID == kCGNullDirectDisplay) {
        printf("[INFO] External E-Ink display (ICND 8001D0) is not connected. Nothing to do.\n");
        return 0;
    }

    // Fast path 1: EDID and logical resolution already match target
    if (!force && isEDIDMatching(&t, &exp) && (!exp.strictLogicalMatch || isResolutionMatching(&t, &exp))) {
        if (t.ditherState != 0) {
            if (setDitherEnabled(NO)) {
                t = collectTelemetry();
                printf("[OK] Display already at %dx%d native / %dx%d (%.1fx); disabled GPU dithering.\n",
                       exp.preferredW, exp.preferredH, exp.logicalW, exp.logicalH, exp.logicalScale);
            } else {
                fprintf(stderr, "[WARN] Display resolution optimal, but failed to disable GPU dithering.\n");
                t = collectTelemetry();
            }
        } else {
            printf("[OK] Display already in optimal state (%dx%d native / %dx%d %.1fx / dither off). Idempotent no-op.\n",
                   exp.preferredW, exp.preferredH, exp.logicalW, exp.logicalH, exp.logicalScale);
        }
        printTelemetryText(&t, &exp);
        return isFullyOptimal(&t, &exp) ? 0 : 1;
    }

    // Fast path 2: Target EDID already active, only logical mode or dithering drifted
    if (!force && isEDIDMatching(&t, &exp)) {
        printf("[STEP] Optimized EDID already active; enforcing %dx%d (%.1fx) and disabling dithering...\n",
               exp.logicalW, exp.logicalH, exp.logicalScale);
        CGDirectDisplayID did = (t.displayID != kCGNullDirectDisplay) ? t.displayID : waitForCGDisplay(kCGDisplayWaitSec);
        if (did == kCGNullDirectDisplay ||
            !switchToMode(did, (size_t)exp.logicalW, (size_t)exp.logicalH, exp.logicalScale, exp.preferredHz)) {
            fprintf(stderr, "[WARN] Failed to switch to %dx%d (%.1fx) directly.\n",
                    exp.logicalW, exp.logicalH, exp.logicalScale);
        }
        pumpRunLoopSeconds(kModeSwitchSettleSec);
        if (!setDitherEnabled(NO)) {
            fprintf(stderr, "[WARN] Could not set enableDither=false on IOMobileFramebufferShim.\n");
        }
        t = collectTelemetry();
        printTelemetryText(&t, &exp);
        return isFullyOptimal(&t, &exp) ? 0 : 1;
    }

    // Phase 1: Ensure hardware DP timing matches target preferred resolution before injecting virtual EDID.
    if (!ensurePhysicalTiming(exp.preferredW, exp.preferredH, exp.preferredHz, YES)) {
        return 1;
    }

    // Phase 2: Inject optimized virtual EDID (with automatic retry & physical timing re-stabilization)
    BOOL edidApplied = NO;
    for (int attempt = 1; attempt <= kMaxEDIDInjectAttempts; attempt++) {
        if (attempt > 1) {
            DisplayTelemetry pre = collectTelemetry();
            if (!pre.online || pre.activeW != exp.preferredW || pre.activeH != exp.preferredH) {
                fprintf(stderr, "[INFO] Physical signal drifted (%dx%d) before retry; re-stabilizing %dx%d...\n",
                        pre.activeW, pre.activeH, exp.preferredW, exp.preferredH);
                if (!ensurePhysicalTiming(exp.preferredW, exp.preferredH, exp.preferredHz, NO)) {
                    break;
                }
            }
        }

        printf("[STEP 2/4] Injecting optimized EDID (attempt %d/%d)...\n", attempt, kMaxEDIDInjectAttempts);
        IOAVServiceRef av = findTargetAVService(syms);
        if (!av) {
            fprintf(stderr, "[WARN] DCPAVServiceProxy for ICND 8001D0 temporarily unavailable, waiting...\n");
            pumpRunLoopSeconds(2.0);
            continue;
        }
        IOReturn r = syms->setVirtualEDIDMode(av, 1, (__bridge CFDataRef)edidData);
        CFRelease(av);
        if (r != kIOReturnSuccess) {
            fprintf(stderr, "[ERROR] IOAVServiceSetVirtualEDIDMode failed: 0x%x\n", r);
            pumpRunLoopSeconds(2.0);
            continue;
        }

        // Wait for macOS DCP + CoreGraphics to process hotplug and confirm virtual EDID stuck.
        pumpRunLoopSeconds(kEdidStickWaitSec);
        t = collectTelemetry();
        if (isEDIDMatching(&t, &exp)) {
            edidApplied = YES;
            break;
        }
        fprintf(stderr, "[WARN] EDID did not stick yet (Native=%dx%d Active=%dx%d Size=%dx%dcm HDR=%s), waiting for reconnect...\n",
                t.nativeW, t.nativeH, t.activeW, t.activeH, t.sizeCmW, t.sizeCmH, t.hdrPQ ? "true" : "false");
        pumpRunLoopSeconds(kEdidRetryCooldownSec);
    }

    if (!edidApplied) {
        fprintf(stderr, "[ERROR] Failed to stabilize optimized EDID.\n");
        printTelemetryText(&t, &exp);
        return 1;
    }

    // Phase 3: Wait for CoreGraphics to expose the re-attached DisplayID, then ensure target logical mode
    printf("[STEP 3/4] Ensuring logical mode %dx%d (%.1fx, %.2fHz)...\n",
           exp.logicalW, exp.logicalH, exp.logicalScale, exp.preferredHz);
    CGDirectDisplayID did = waitForCGDisplay(kCGDisplayWaitSec);
    t = collectTelemetry();
    if (did != kCGNullDirectDisplay && !isResolutionMatching(&t, &exp)) {
        if (!switchToMode(did, (size_t)exp.logicalW, (size_t)exp.logicalH, exp.logicalScale, exp.preferredHz)) {
            fprintf(stderr, "[WARN] Could not explicitly switch to %dx%d (%.1fx).\n",
                    exp.logicalW, exp.logicalH, exp.logicalScale);
        }
        pumpRunLoopSeconds(kModeSwitchSettleSec);
    }

    // Phase 4: Disable GPU temporal dithering on ICND 8001D0
    printf("[STEP 4/4] Disabling Apple Silicon GPU temporal dithering on ICND 8001D0...\n");
    if (!setDitherEnabled(NO)) {
        fprintf(stderr, "[WARN] Could not set enableDither=false on IOMobileFramebufferShim.\n");
    }

    t = collectTelemetry();
    printf("[DONE] Fine-tune complete.\n");
    printTelemetryText(&t, &exp);
    return isFullyOptimal(&t, &exp) ? 0 : 1;
}

static int cmdReset(BOOL restoreDither) {
    const IOAVSymbols *syms = NULL;
    if (!ensureIOAVSymbolsOrLog(&syms)) return 1;

    IOAVServiceRef av = findTargetAVService(syms);
    if (!av) {
        printf("[INFO] External E-Ink display (ICND 8001D0) not connected.\n");
        return 0;
    }
    IOReturn r = syms->setVirtualEDIDMode(av, 0, NULL);
    CFRelease(av);
    if (r != kIOReturnSuccess) {
        fprintf(stderr, "[ERROR] Failed to restore factory EDID: 0x%x\n", r);
        return 1;
    }

    if (restoreDither) {
        pumpRunLoopSeconds(1.0);
        if (setDitherEnabled(YES)) {
            printf("[OK] Restored factory EDID and re-enabled GPU dithering on ICND 8001D0.\n");
        } else {
            fprintf(stderr, "[WARN] Restored factory EDID, but could not re-enable GPU dithering.\n");
        }
    } else {
        printf("[OK] Restored factory EDID on ICND 8001D0 (GPU dithering unchanged; pass --restore-dither to re-enable).\n");
    }
    return 0;
}

// MARK: - CLI Parsing & Entrypoint

static void printUsage(FILE *stream) {
    fprintf(stream,
            "Usage: b13pro-ctl [options] [command] [args]\n\n"
            "Optimize Bigme B13 Pro (ICND 8001D0) E-Ink display on Apple Silicon Macs:\n"
            "  - 3200x2400@60Hz native DisplayPort signal (1:1 physical pixel alignment)\n"
            "  - 1600x1200 (2x HiDPI) logical mode (~300 PPI)\n"
            "  - 8-bit RGB Full output without bogus HDR10/BT.2020 metadata\n"
            "  - Apple Silicon GPU temporal dithering disabled\n\n"
            "Commands:\n"
            "  apply [--force] [--edid <path>]  Apply optimizations (default command).\n"
            "                                   Uses the built-in optimized EDID unless --edid is set.\n"
            "  status [--json]                  Show current hardware timing, mode, and dither state.\n"
            "  detect                           Check whether ICND 8001D0 is connected (exit 0/1).\n"
            "  reset [--restore-dither]         Restore factory EDID in memory (non-destructive).\n"
            "  dither <off|on>                  Toggle GPU temporal dithering on ICND 8001D0.\n"
            "  help                             Show this help message.\n\n"
            "Global Options:\n"
            "  --wait <seconds>                 Wait N seconds before running the command.\n"
            "  -v, --version                    Show version information.\n"
            "  -h, --help                       Show this help message.\n");
}

static void printVersion(void) {
#if defined(__arm64__) || defined(__aarch64__)
    const char *arch = "arm64";
#else
    const char *arch = "non-arm64";
#endif
    printf("b13pro-ctl %s (%s)\n", B13PRO_VERSION, arch);
}

static BOOL parseNonNegativeDouble(const char *str, double *outVal) {
    if (!str || str[0] == '\0') return NO;
    char *end = NULL;
    errno = 0;
    double val = strtod(str, &end);
    if (errno != 0 || end == str || *end != '\0' || !isfinite(val) || val < 0.0) {
        return NO;
    }
    if (outVal) *outVal = val;
    return YES;
}

int main(int argc, const char *argv[]) {
    setvbuf(stdout, NULL, _IOLBF, 0);

    @autoreleasepool {
        NSString *cmd = nil;
        NSString *edidPath = nil;
        NSString *ditherArg = nil;
        BOOL force = NO;
        BOOL jsonOut = NO;
        BOOL restoreDither = NO;
        double waitSec = 0.0;

        for (int i = 1; i < argc; i++) {
            const char *arg = argv[i];
            if (strcmp(arg, "-h") == 0 || strcmp(arg, "--help") == 0) {
                printUsage(stdout);
                return 0;
            }
            if (strcmp(arg, "-v") == 0 || strcmp(arg, "--version") == 0) {
                printVersion();
                return 0;
            }
            if (strcmp(arg, "--wait") == 0) {
                if (i + 1 >= argc || !parseNonNegativeDouble(argv[i + 1], &waitSec)) {
                    fprintf(stderr, "[ERROR] --wait requires a non-negative number of seconds.\n");
                    return 2;
                }
                i++;
                continue;
            }
            if (strcmp(arg, "--edid") == 0) {
                if (i + 1 >= argc || argv[i + 1][0] == '\0') {
                    fprintf(stderr, "[ERROR] --edid requires a file path.\n");
                    return 2;
                }
                edidPath = [NSString stringWithUTF8String:argv[++i]];
                continue;
            }
            if (strcmp(arg, "--force") == 0) {
                force = YES;
                continue;
            }
            if (strcmp(arg, "--json") == 0) {
                jsonOut = YES;
                continue;
            }
            if (strcmp(arg, "--restore-dither") == 0) {
                restoreDither = YES;
                continue;
            }
            if (arg[0] == '-') {
                fprintf(stderr, "[ERROR] Unknown option: %s\n", arg);
                fprintf(stderr, "Run 'b13pro-ctl --help' for usage.\n");
                return 2;
            }

            if (!cmd) {
                if (strcmp(arg, "apply") == 0 ||
                    strcmp(arg, "status") == 0 ||
                    strcmp(arg, "detect") == 0 ||
                    strcmp(arg, "reset") == 0 ||
                    strcmp(arg, "dither") == 0 ||
                    strcmp(arg, "help") == 0) {
                    cmd = [NSString stringWithUTF8String:arg];
                    continue;
                }
                fprintf(stderr, "[ERROR] Unknown command: %s\n", arg);
                fprintf(stderr, "Run 'b13pro-ctl --help' for usage.\n");
                return 2;
            }

            if ([cmd isEqualToString:@"dither"] && !ditherArg) {
                ditherArg = [NSString stringWithUTF8String:arg];
                continue;
            }

            fprintf(stderr, "[ERROR] Unexpected argument: %s\n", arg);
            fprintf(stderr, "Run 'b13pro-ctl --help' for usage.\n");
            return 2;
        }

        if (!cmd) {
            cmd = @"apply";
        }

        if ([cmd isEqualToString:@"help"]) {
            printUsage(stdout);
            return 0;
        }

        // Validate option/command combinations before sleeping or locking
        if ([cmd isEqualToString:@"apply"]) {
            if (jsonOut || restoreDither) {
                fprintf(stderr, "[ERROR] --json / --restore-dither are not valid with 'apply'.\n");
                return 2;
            }
        } else if ([cmd isEqualToString:@"status"]) {
            if (force || edidPath || restoreDither) {
                fprintf(stderr, "[ERROR] Only --json and --wait are valid with 'status'.\n");
                return 2;
            }
        } else if ([cmd isEqualToString:@"detect"]) {
            if (force || edidPath || jsonOut || restoreDither) {
                fprintf(stderr, "[ERROR] 'detect' only accepts --wait.\n");
                return 2;
            }
        } else if ([cmd isEqualToString:@"reset"]) {
            if (force || edidPath || jsonOut) {
                fprintf(stderr, "[ERROR] Only --restore-dither and --wait are valid with 'reset'.\n");
                return 2;
            }
        } else if ([cmd isEqualToString:@"dither"]) {
            if (force || edidPath || jsonOut || restoreDither) {
                fprintf(stderr, "[ERROR] 'dither' only accepts <off|on> and --wait.\n");
                return 2;
            }
            if (!ditherArg || (![ditherArg isEqualToString:@"on"] && ![ditherArg isEqualToString:@"off"])) {
                fprintf(stderr, "[ERROR] Usage: b13pro-ctl dither <off|on>\n");
                return 2;
            }
        }

        if (waitSec > 0.0) {
            pumpRunLoopSeconds(waitSec);
        }

        // Read-only commands (no concurrency lock required)
        if ([cmd isEqualToString:@"detect"]) {
            DisplayTelemetry t = collectTelemetry();
            if (t.online || t.displayID != kCGNullDirectDisplay) {
                printf("ICND 8001D0 connected (DisplayID=%u, Native=%dx%d, Active=%dx%d)\n",
                       t.displayID, t.nativeW, t.nativeH, t.activeW, t.activeH);
                return 0;
            }
            printf("ICND 8001D0 not connected\n");
            return 1;
        }
        if ([cmd isEqualToString:@"status"]) {
            DisplayTelemetry t = collectTelemetry();
            EDIDExpectation exp = defaultExpectation();
            if (jsonOut) {
                printTelemetryJSON(&t, &exp);
            } else {
                printTelemetryText(&t, &exp);
            }
            return 0;
        }

        // Mutating commands (protected by advisory flock)
        int lockFd = acquireInstanceLock();
        if (lockFd < 0) return 1;

        int exitCode = 0;
        if ([cmd isEqualToString:@"apply"]) {
            exitCode = cmdApply(edidPath, force);
        } else if ([cmd isEqualToString:@"reset"]) {
            exitCode = cmdReset(restoreDither);
        } else if ([cmd isEqualToString:@"dither"]) {
            BOOL enable = [ditherArg isEqualToString:@"on"];
            if (setDitherEnabled(enable)) {
                printf("[OK] Set enableDither=%s on ICND 8001D0.\n", enable ? "true" : "false");
                exitCode = 0;
            } else {
                fprintf(stderr, "[ERROR] Failed to set enableDither (is ICND 8001D0 connected?).\n");
                exitCode = 1;
            }
        }

        releaseInstanceLock(lockFd);
        return exitCode;
    }
}
