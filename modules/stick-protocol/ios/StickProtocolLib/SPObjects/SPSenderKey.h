//
//  SPSenderKey.h
//  STiiiCK
//
//  Created by Omar Basem on 12/08/2020.
//  Copyright © 2018-2022 Sticknet. All rights reserved.
//

#import "YapDatabaseObject.h"

NS_ASSUME_NONNULL_BEGIN

@interface SPSenderKey : YapDatabaseObject

@property (nonatomic) int32_t keyId;
@property (nonatomic, strong, nullable) NSData *keyData;

/** Legacy (before 1.3.0): keyed by the 32-bit hash of the sender key name. Read for migration only. */
- (nullable instancetype)initWithKeyId:(int32_t)keyId keyData:(nullable NSData *)keyData;

/** Keyed by the full sender key name (`groupId::sender::deviceId`). Every write uses this form. */
- (nullable instancetype)initWithName:(NSString *)name keyData:(nullable NSData *)keyData;

+ (NSString *)uniqueKeyForKeyId:(int32_t)keyId;

@end

NS_ASSUME_NONNULL_END



