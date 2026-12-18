#import <Foundation/Foundation.h>
#import "SKVerifiedCodec.h"
NS_ASSUME_NONNULL_BEGIN
@interface SKBLEManager : NSObject
@property(nonatomic,copy,nullable) void (^onChange)(void);
@property(nonatomic,copy,nullable) void (^onRSSI)(int rssi);
@property(nonatomic,copy,nullable) void (^onVehicleStatus)(NSDictionary *status);
@property(nonatomic,strong,nullable) id<SKVerifiedCodec> codec;
// Synchronous main-queue hook: persists consumed counter/pending BEFORE returning.
@property(nonatomic,copy,nullable) NSDictionary * _Nullable (^reserveCommand)(NSString *sessionID, uint8_t command);
// Called only for a matched positive reply after acknowledged write, within 8 seconds.
@property(nonatomic,copy,nullable) BOOL (^recordProtocolACK)(NSString *operationID, NSString *sessionID, uint8_t command, uint16_t counter, NSTimeInterval receivedUptime);
@property(nonatomic,readonly,copy) NSArray<NSDictionary *> *devices;
@property(nonatomic,readonly,copy) NSArray<NSString *> *events;
@property(nonatomic,readonly,copy) NSString *status;
@property(nonatomic,readonly,copy,nullable) NSString *selectedIdentifier;
@property(nonatomic,readonly,nullable) NSNumber *RSSI;
@property(nonatomic,readonly,nullable) NSNumber *signalRSSI;
@property(nonatomic,readonly,nullable,copy) NSDictionary *vehicleStatusObservation;
@property(nonatomic,readonly) NSTimeInterval vehicleStatusObservationAt;
@property(nonatomic,readonly) BOOL authenticated;
@property(nonatomic,readonly) BOOL hasKey;
@property(nonatomic,readonly) BOOL scanning;
@property(nonatomic,readonly) BOOL busy;
@property(nonatomic,readonly) BOOL scanRequested;
@property(nonatomic,readonly) BOOL hasOutstandingOperations;
@property(nonatomic,readonly) BOOL bindingMatchesSelection;
@property(nonatomic,readonly) BOOL targetConfigurationComplete;
@property(nonatomic,readonly) BOOL protocolSendEnabled; /* Strict Swift codec + explicit target rules + durable journal hooks only. */
@property(nonatomic,readonly,copy) NSString *targetConfigurationStatus;
@property(nonatomic,readonly,nullable) NSNumber *configuredNextCounter;
- (void)startScan; /* Foreground unfiltered read-only discovery; no auth or commands. */
- (void)stopScan;
- (BOOL)selectIdentifier:(NSString *)identifier error:(NSError **)error NS_SWIFT_NAME(select(identifier:)); /* Must be in discovered devices. Does not connect. */
- (BOOL)importKeyJSON:(NSData *)data error:(NSError **)error NS_SWIFT_NAME(importKey(json:)); /* Requires selected peer, binds key to it. JSON dkey + keyNumber; do not log. */
- (BOOL)importLegacyCredentialWithUID:(NSData *)uid11 password14:(NSData *)password14 error:(NSError **)error NS_SWIFT_NAME(importLegacyCredential(uid:password14:)); /* Requires selected peer; stores 11-byte UID + 14-byte derived password; do not log. */
@property(nonatomic,readonly,copy,nullable) NSString *credentialFamily; /* dk or legacy when a key is stored. */
- (void)removeKey; /* Disconnect and delete this app's single key only. */
- (BOOL)importTargetJSON:(NSData *)data error:(NSError **)error NS_SWIFT_NAME(importTarget(json:));
- (void)clearTargetConfiguration; /* In-memory only; never inferred from advertisements. */
- (void)inspectSelected; /* Explicit selected discovered peer only. Discover GATT UUID/properties, NO writes/subscriptions/auth/keys. Disconnect when finished. */
- (void)connect; /* Explicit current bound peer only; fresh nonce/auth on every connection. */
- (void)disconnect;
- (void)readRSSI;
- (void)sendControl:(uint8_t)control completion:(void (^)(BOOL confirmed,NSString *message))completion;
@end
NS_ASSUME_NONNULL_END
