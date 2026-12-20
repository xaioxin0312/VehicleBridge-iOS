#import <Foundation/Foundation.h>
#import <CoreLocation/CoreLocation.h>
#import "SKBLEManager.h"
NS_ASSUME_NONNULL_BEGIN
@interface SKCoordinator : NSObject <CLLocationManagerDelegate>
@property(nonatomic,readonly,strong) SKBLEManager *link;
@property(nonatomic,copy,nullable) void (^onChange)(void);
@property(nonatomic,readonly) BOOL manualACKsConfirmed; /* Protocol ACKs only; never physical state. */
@property(nonatomic,readonly) BOOL automationSendEnabled; /* Authenticated, protocol-ready and automatic unlock/lock enabled. */
@property(nonatomic,readonly) BOOL autoUnlock;
@property(nonatomic,readonly) BOOL autoLock;
@property(nonatomic,readonly) NSInteger nearRSSI;
@property(nonatomic,readonly) NSInteger farRSSI;
@property(nonatomic,readonly,copy) NSString *automationStatus;
@property(nonatomic,readonly,copy) NSString *beaconStatus;
@property(nonatomic,readonly) BOOL beaconRequired;
- (BOOL)setAutomaticUnlock:(BOOL)unlock lock:(BOOL)lock error:(NSError **)error NS_SWIFT_NAME(setAutomation(unlock:lock:));
- (BOOL)setNear:(NSInteger)near far:(NSInteger)far error:(NSError **)error NS_SWIFT_NAME(setThresholds(near:far:));
- (void)manualControl:(uint8_t)command completion:(void (^)(BOOL,NSString *))completion NS_SWIFT_NAME(manualControl(_:completion:));
- (void)invalidateVerification;
- (void)configureBeaconUUID:(NSString *)uuid major:(uint16_t)major minor:(uint16_t)minor NS_SWIFT_NAME(configureBeacon(uuid:major:minor:));
- (void)disableBeacon;
- (void)requestNotifications;
- (NSString *)gattDiagnosticText; /* Only protocol service UUIDs/properties, never peer ID/name/values. */
- (NSString *)diagnosticText;
@end
NS_ASSUME_NONNULL_END
