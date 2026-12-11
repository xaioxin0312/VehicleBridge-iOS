#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
// Runtime codec interface. The retained portable C reference never implements it.
// All calls belong to the BLE manager's main serial session queue.
@protocol SKVerifiedCodec <NSObject>
@property(nonatomic,readonly) BOOL sessionValid;
- (NSData *)wakeFrame;
- (nullable NSData *)randomFrameWithRandom:(NSData *)random keyNumber:(uint8_t)keyNumber NS_SWIFT_NAME(randomFrame(random:keyNumber:));
- (BOOL)beginSessionWithDkey:(NSData *)dkey carRandom:(NSData *)carRandom appRandom:(NSData *)appRandom NS_SWIFT_NAME(beginSession(dkey:carRandom:appRandom:));
- (nullable NSData *)authenticationFrame;
- (nullable NSData *)controlFrameWithCommand:(uint8_t)command counter:(uint16_t)counter NS_SWIFT_NAME(controlFrame(command:counter:));
// Validated and parsed records only; no unvalidated bytes escape the Swift stream.
- (nullable NSArray<NSDictionary *> *)consumeNotification:(NSData *)data;
- (void)resetNotificationStream;
- (void)clearSession;
@end
NS_ASSUME_NONNULL_END
