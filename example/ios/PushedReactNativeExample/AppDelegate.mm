#import "AppDelegate.h"

#import <React/RCTBundleURLProvider.h>

// Declared rather than imported: the pod's generated Swift header only exists at build
// time. The class is exported as @objc(PushedReactNative), so the linker resolves this.
@interface PushedReactNative : NSObject
+ (void)registerBackgroundTasks;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions
{
  self.moduleName = @"PushedReactNativeExample";
  // You can add your custom initial props in the dictionary below.
  // They will be passed down to the ViewController used by React Native.
  self.initialProps = @{};

  // Has to happen before this method returns, so it cannot wait for startService.
  [PushedReactNative registerBackgroundTasks];

  return [super application:application didFinishLaunchingWithOptions:launchOptions];
}

// No APNS methods here on purpose: the SDK proxies them and delivers the payload to the
// module through onApnsMessageReceived.

- (NSURL *)sourceURLForBridge:(RCTBridge *)bridge
{
  return [self bundleURL];
}

- (NSURL *)bundleURL
{
#if DEBUG
  return [[RCTBundleURLProvider sharedSettings] jsBundleURLForBundleRoot:@"index"];
#else
  return [[NSBundle mainBundle] URLForResource:@"main" withExtension:@"jsbundle"];
#endif
}

@end
