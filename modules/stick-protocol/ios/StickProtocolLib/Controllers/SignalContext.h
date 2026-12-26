//
//  SignalContext.h
//  SignalProtocol-ObjC
//
//  Created by Chris Ballinger on 6/26/16.
//
//

@import Foundation;
#import "SignalStorage.h"

NS_ASSUME_NONNULL_BEGIN
@interface SignalContext : NSObject

@property (nonatomic, strong, readonly) SignalStorage *storage;

- (nullable instancetype) initWithStorage:(SignalStorage*)storage;

/// XEdDSA signature (64 bytes) of `data` by a Curve25519 private scalar (32 bytes), as Curve.calculateSignature.
- (nullable NSData*)signData:(NSData*)data withPrivateKey:(NSData*)privateKey;
/// Whether `signature` is the signature of `data` by the 33-byte serialized public key, as Curve.verifySignature.
+ (BOOL)verifySignature:(NSData*)signature ofData:(NSData*)data withPublicKey:(NSData*)publicKey;

@end
NS_ASSUME_NONNULL_END