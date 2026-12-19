#import <Foundation/Foundation.h>

__attribute__((constructor))
static void SunflowerESP32Bootstrap(void) {
  @autoreleasepool {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *existingHost = [defaults stringForKey:@"WazeMod.hud.host"];
    if (existingHost == nil || existingHost.length == 0) {
      [defaults setObject:@"127.0.0.1:18080/hlp" forKey:@"WazeMod.hud.host"];
      [defaults synchronize];
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
      Class hookClass = NSClassFromString(@"SFWazeDirectHook");
      SEL hookSel = NSSelectorFromString(@"installHooks");
      if (hookClass != Nil && [hookClass respondsToSelector:hookSel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [hookClass performSelector:hookSel];
#pragma clang diagnostic pop
      }
      Class runtimeClass = NSClassFromString(@"SunflowerRuntime");
      SEL earlySel = NSSelectorFromString(@"startHlpEarly");
      if (runtimeClass != Nil && [runtimeClass respondsToSelector:earlySel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [runtimeClass performSelector:earlySel];
#pragma clang diagnostic pop
      }
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
      Class runtimeClass = NSClassFromString(@"SunflowerRuntime");
      SEL sel = NSSelectorFromString(@"bootstrap");
      if (runtimeClass != Nil && [runtimeClass respondsToSelector:sel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        [runtimeClass performSelector:sel];
#pragma clang diagnostic pop
      }
    });
  }
}
