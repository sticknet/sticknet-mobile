//
//  KeyPair.h
//  Pods
//
//  Created by Chris Ballinger on 6/30/16.
//
//

@import Foundation;

NS_ASSUME_NONNULL_BEGIN
@interface KeyPair : NSObject <NSSecureCoding>

/**
 * Whether `privateKey` (32 bytes) is the scalar behind `publicKey` (33 bytes with the type byte, as serialized).
 * Used to tell a correctly decrypted key from a wrong password or a damaged ciphertext, which the stored key
 * format cannot detect on its own.
 */
+ (BOOL)privateKey:(NSData *)privateKey matchesPublicKey:(NSData *)publicKey;


@property (nonatomic, strong, readonly) NSData *publicKey;
@property (nonatomic, strong, readonly) NSData *privateKey;

- (nullable instancetype) initWithPublicKey:(NSData*)publicKey
                                 privateKey:(NSData*)privateKey
                                      error:(NSError**)error;

@end
NS_ASSUME_NONNULL_END
