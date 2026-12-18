#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
// Runtime codec interfaces. The retained portable C reference never implements them.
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

// Legacy/KA is a separate state machine. The manager drives it only when the
// Keychain credential and target profile both declare the legacy family.
@protocol SKLegacyCodec <SKVerifiedCodec>
- (BOOL)beginLegacySessionWithUID:(NSData *)uid11 password14:(NSData *)password14 nowMs:(uint64_t)nowMs NS_SWIFT_NAME(beginLegacySession(uid:password14:nowMs:));
- (nullable NSDictionary<NSString *, id> *)pollLegacyFrameAtNowMs:(uint64_t)nowMs NS_SWIFT_NAME(pollLegacyFrame(nowMs:));
- (BOOL)legacyWriteCompletedSequence:(uint32_t)sequence success:(BOOL)success nowMs:(uint64_t)nowMs NS_SWIFT_NAME(legacyWriteCompleted(sequence:success:nowMs:));
- (BOOL)legacyTickAtNowMs:(uint64_t)nowMs NS_SWIFT_NAME(legacyTick(nowMs:));
- (BOOL)queueLegacyControlCommand:(uint8_t)command serial:(uint16_t)serial operationID:(uint64_t)operationID timeoutMs:(uint32_t)timeoutMs nowMs:(uint64_t)nowMs NS_SWIFT_NAME(queueLegacyControl(command:serial:operationID:timeoutMs:nowMs:));
@end
NS_ASSUME_NONNULL_END
