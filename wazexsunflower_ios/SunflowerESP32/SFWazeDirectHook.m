#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>
#import <zlib.h>

// ============================================================================
// C zlib / gzip decompression helper called directly from Swift via @_silgen_name
// ============================================================================
int sf_zlib_decompress(const uint8_t *src, int srcLen, uint8_t **outBuf, int *outLen) {
  if (!src || srcLen <= 0 || !outBuf || !outLen) return -1;
  *outBuf = NULL;
  *outLen = 0;

  z_stream strm;
  memset(&strm, 0, sizeof(strm));
  strm.next_in = (Bytef *)src;
  strm.avail_in = (uInt)srcLen;

  int windowBits = MAX_WBITS;
  if (srcLen >= 2 && src[0] == 0x1F && src[1] == 0x8B) {
    windowBits = 16 + MAX_WBITS; // gzip
  } else if (srcLen >= 2 && src[0] == 0x78) {
    windowBits = MAX_WBITS; // zlib
  } else {
    windowBits = 16 + MAX_WBITS; // fallback try gzip/auto
  }

  if (inflateInit2(&strm, windowBits) != Z_OK) {
    return -2;
  }

  size_t capacity = (size_t)srcLen * 4;
  if (capacity < 65536) capacity = 65536;
  const size_t maxCap = 4 * 1024 * 1024; // 4 MB safety cap per tile

  uint8_t *buf = (uint8_t *)malloc(capacity);
  if (!buf) {
    inflateEnd(&strm);
    return -3;
  }

  int status = Z_OK;
  while (status == Z_OK) {
    if (strm.total_out >= capacity) {
      if (capacity >= maxCap) {
        free(buf);
        inflateEnd(&strm);
        return -4;
      }
      size_t newCap = capacity * 2;
      if (newCap > maxCap) newCap = maxCap;
      uint8_t *tmp = (uint8_t *)realloc(buf, newCap);
      if (!tmp) {
        free(buf);
        inflateEnd(&strm);
        return -5;
      }
      buf = tmp;
      capacity = newCap;
    }

    strm.next_out = buf + strm.total_out;
    strm.avail_out = (uInt)(capacity - strm.total_out);
    status = inflate(&strm, Z_NO_FLUSH);
  }

  if (status != Z_STREAM_END) {
    free(buf);
    inflateEnd(&strm);
    return -6;
  }

  *outBuf = buf;
  *outLen = (int)strm.total_out;
  inflateEnd(&strm);
  return 0;
}

void sf_free_buffer(uint8_t *buf) {
  if (buf) free(buf);
}

// ============================================================================
// Direct Objective-C Runtime Hooks into Waze iOS 5.23.0
// ============================================================================
static void SFDispatchTelemetry(NSDictionary *dict) {
  if (!dict || dict.count == 0) return;
  Class runtimeClass = NSClassFromString(@"SunflowerRuntime");
  SEL sel = NSSelectorFromString(@"updateDirectHookWithDictionary:");
  if (runtimeClass != Nil && [runtimeClass respondsToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    [runtimeClass performSelector:sel withObject:dict];
#pragma clang diagnostic pop
  }
}

static NSString *SFSafeStringProperty(id obj, NSString *selName) {
  if (!obj) return nil;
  @try {
    SEL s = NSSelectorFromString(selName);
    if ([obj respondsToSelector:s]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
      id val = [obj performSelector:s];
#pragma clang diagnostic pop
      if ([val isKindOfClass:[NSString class]]) {
        return (NSString *)val;
      }
    }
  } @catch (__unused NSException *e) {}
  return nil;
}

static NSNumber *SFSafeNumberKvc(id obj, NSString *key) {
  if (!obj) return nil;
  @try {
    id val = [obj valueForKey:key];
    if ([val isKindOfClass:[NSNumber class]]) {
      return (NSNumber *)val;
    }
  } @catch (__unused NSException *e) {}
  return nil;
}

static int SFMapWazeImageNameToEspTurn(NSString *imageName, BOOL isRoundabout) {
  if (!imageName || imageName.length == 0) return 0;
  NSString *l = [imageName lowercaseString];
  if ([l containsString:@"u_turn"] || [l containsString:@"uturn"]) {
    return 4;
  }
  if ([l containsString:@"sharp_left"]) return 7;
  if ([l containsString:@"slight_left"] || [l containsString:@"keep_left"]) return 5;
  if ([l containsString:@"left"]) return 6;
  if ([l containsString:@"sharp_right"]) return 3;
  if ([l containsString:@"slight_right"] || [l containsString:@"keep_right"]) return 1;
  if ([l containsString:@"right"]) return 2;
  if (isRoundabout) return 0;
  return 0;
}

// Saved original IMPs
static void (*g_origSpeedometerUpdate)(id, SEL, NSInteger, NSInteger, id, NSInteger, BOOL, BOOL) = NULL;
static void (*g_origSetStreetName)(id, SEL, id, BOOL) = NULL;
static void (*g_origSetNextDirection)(id, SEL, id, BOOL) = NULL;
static id (*g_origCurrentNavUpdateData)(id, SEL) = NULL;

static void SFHook_SpeedometerUpdate(
    id self, SEL _cmd,
    NSInteger currentSpeed,
    NSInteger allowedSpeed,
    id units,
    NSInteger alertOffset,
    BOOL alertOffsetFixed,
    BOOL debugLimit) {
  if (g_origSpeedometerUpdate) {
    g_origSpeedometerUpdate(self, _cmd, currentSpeed, allowedSpeed, units, alertOffset, alertOffsetFixed, debugLimit);
  }
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  if (currentSpeed >= 0 && currentSpeed < 400) {
    d[@"speed"] = @(currentSpeed);
  }
  if (allowedSpeed > 0 && allowedSpeed < 300) {
    d[@"limit"] = @(allowedSpeed);
  }
  if (currentSpeed >= 0 && allowedSpeed > 0) {
    NSInteger effLimit = allowedSpeed + (alertOffset > 0 ? alertOffset : 0);
    d[@"over"] = @(currentSpeed > effLimit ? 1 : 0);
  }
  SFDispatchTelemetry(d);
}

static void SFHook_SetStreetName(id self, SEL _cmd, id streetName, BOOL hov) {
  if (g_origSetStreetName) {
    g_origSetStreetName(self, _cmd, streetName, hov);
  }
  if ([streetName isKindOfClass:[NSString class]]) {
    NSString *s = [(NSString *)streetName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (s.length > 0) {
      SFDispatchTelemetry(@{@"currentStreet": s});
    }
  }
}

static void SFHook_SetNextDirection(id self, SEL _cmd, id item, BOOL animated) {
  if (g_origSetNextDirection) {
    g_origSetNextDirection(self, _cmd, item, animated);
  }
  if (item == nil) {
    SFDispatchTelemetry(@{@"nav": @0});
    return;
  }
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  d[@"nav"] = @1;
  NSString *name = SFSafeStringProperty(item, @"name");
  if (name && name.length > 0) {
    d[@"nextStreet"] = name;
  }
  NSString *imgName = SFSafeStringProperty(item, @"imageName");
  NSNumber *isRbNum = SFSafeNumberKvc(item, @"isRoundabout");
  BOOL isRb = isRbNum ? [isRbNum boolValue] : NO;
  d[@"turn"] = @(SFMapWazeImageNameToEspTurn(imgName, isRb));
  SFDispatchTelemetry(d);
}

static id SFHook_CurrentNavUpdateData(id self, SEL _cmd) {
  id data = g_origCurrentNavUpdateData ? g_origCurrentNavUpdateData(self, _cmd) : nil;
  if (data) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"nav"] = @1;
    NSNumber *distTurn = SFSafeNumberKvc(data, @"distanceToTurn");
    if (distTurn) d[@"turnDist"] = @(MAX(0, [distTurn intValue]));
    NSNumber *distDest = SFSafeNumberKvc(data, @"distanceToFinalDestination");
    if (distDest) d[@"remainingMeters"] = @(MAX(0, [distDest intValue]));
    NSNumber *timeDest = SFSafeNumberKvc(data, @"timeToFinalDestination");
    if (timeDest) {
      int secs = [timeDest intValue];
      int mins = secs > 0 ? (secs + 59) / 60 : 0;
      d[@"etaMinutes"] = @(mins);
    }
    @try {
      id streetBridge = [data valueForKey:@"streetDataBridge"];
      if (streetBridge) {
        NSString *st = SFSafeStringProperty(streetBridge, @"streetName");
        if (st && st.length > 0) {
          d[@"currentStreet"] = st;
        }
      }
    } @catch (__unused NSException *e) {}
    SFDispatchTelemetry(d);
  }
  return data;
}

@interface SFWazeDirectHook : NSObject
+ (void)installHooks;
@end

@implementation SFWazeDirectHook

+ (void)installHooks {
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    // 1. SpeedometerVC
    Class spdCls = NSClassFromString(@"SpeedometerVC");
    SEL spdSel = NSSelectorFromString(@"speedometerDidUpdateWithCurrentSpeed:allowedSpeed:units:alertOffset:alertOffsetFixed:debugLimit:");
    if (spdCls && spdSel) {
      Method m = class_getInstanceMethod(spdCls, spdSel);
      if (m) {
        g_origSpeedometerUpdate = (void (*)(id, SEL, NSInteger, NSInteger, id, NSInteger, BOOL, BOOL))method_getImplementation(m);
        method_setImplementation(m, (IMP)SFHook_SpeedometerUpdate);
      }
    }

    // 2. CurrentStreetSignVC
    Class strCls = NSClassFromString(@"CurrentStreetSignVC");
    SEL strSel = NSSelectorFromString(@"setStreetName:hov:");
    if (strCls && strSel) {
      Method m = class_getInstanceMethod(strCls, strSel);
      if (m) {
        g_origSetStreetName = (void (*)(id, SEL, id, BOOL))method_getImplementation(m);
        method_setImplementation(m, (IMP)SFHook_SetStreetName);
      }
    }

    // 3. DirectionsViewController
    Class dirCls = NSClassFromString(@"DirectionsViewController");
    SEL dirSel = NSSelectorFromString(@"setNextDirection:animated:");
    if (dirCls && dirSel) {
      Method m = class_getInstanceMethod(dirCls, dirSel);
      if (m) {
        g_origSetNextDirection = (void (*)(id, SEL, id, BOOL))method_getImplementation(m);
        method_setImplementation(m, (IMP)SFHook_SetNextDirection);
      }
    }

    // 4. NavigationStateProviderBridge
    Class navCls = NSClassFromString(@"NavigationStateProviderBridge");
    SEL navSel = NSSelectorFromString(@"currentNavigationUpdateData");
    if (navCls && navSel) {
      Method m = class_getInstanceMethod(navCls, navSel);
      if (m) {
        g_origCurrentNavUpdateData = (id (*)(id, SEL))method_getImplementation(m);
        method_setImplementation(m, (IMP)SFHook_CurrentNavUpdateData);
      }
    }
  });
}

@end
