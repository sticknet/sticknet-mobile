//
//  SignalContext.m
//  SignalProtocol-ObjC
//
//  Created by Chris Ballinger on 6/26/16.
//
//

#import "SignalContext.h"
#import "SignalContext_Internal.h"
#import "CommonCryptoProvider.h"
#import "SignalStorage_Internal.h"
#import <StickySignalProtocolC/StickySignalProtocolC.h>

static void signal_lock(void *user_data);
static void signal_unlock(void *user_data);
static void signal_log(int level, const char *message, size_t len, void *user_data);

@implementation SignalContext

- (void) dealloc {
    if (_context) {
        signal_context_destroy(_context);
    }
    _context = NULL;
}

- (nullable NSData*)signData:(NSData*)data withPrivateKey:(NSData*)privateKey {
    if (!data || !privateKey || privateKey.length != 32) { return nil; }
    ec_private_key *private = NULL;
    if (curve_decode_private_point(&private, privateKey.bytes, privateKey.length, _context) < 0 || !private) { return nil; }
    signal_buffer *signature = NULL;
    NSData *result = nil;
    if (curve_calculate_signature(_context, &signature, private, data.bytes, data.length) >= 0 && signature) {
        result = [NSData dataWithBytes:signal_buffer_data(signature) length:signal_buffer_len(signature)];
        signal_buffer_free(signature);
    }
    SIGNAL_UNREF(private);
    return result;
}

+ (BOOL)verifySignature:(NSData*)signature ofData:(NSData*)data withPublicKey:(NSData*)publicKey {
    if (!signature || !data || !publicKey || publicKey.length != 33 || signature.length != 64) { return NO; }
    ec_public_key *public = NULL;
    if (curve_decode_point(&public, publicKey.bytes, publicKey.length, NULL) < 0 || !public) { return NO; }
    int result = curve_verify_signature(public, data.bytes, data.length, signature.bytes, signature.length);
    SIGNAL_UNREF(public);
    return result == 1;
}

- (instancetype) initWithStorage:(SignalStorage *)storage {
    NSParameterAssert(storage);
    if (self = [super init]) {
        int result = signal_context_create(&_context, (__bridge void *)(self));
        if (result != 0) {
            return nil;
        }
        
        // Setup crypto provider
        _cryptoProvider = [[CommonCryptoProvider alloc] init];
        signal_crypto_provider cryptoProvider = [_cryptoProvider cryptoProvider];
        signal_context_set_crypto_provider(_context, &cryptoProvider);
        
        // Logs & Locking
        _lock = [[NSRecursiveLock alloc] init];
        signal_context_set_locking_functions(_context, signal_lock, signal_unlock);
        signal_context_set_log_function(_context, signal_log);

        
        // Storage
        _storage = storage;
        [_storage setupWithContext:_context];
    }
    return self;
}

@end

#pragma mark Locking

static void signal_lock(void *user_data) {
    SignalContext *context = (__bridge SignalContext *)(user_data);
    [context.lock lock];
}

static void signal_unlock(void *user_data) {
    SignalContext *context = (__bridge SignalContext *)(user_data);
    [context.lock unlock];
}

#pragma mark Logging

static void signal_log(int level, const char *message, size_t len, void *user_data) {
#if DEBUG
    NSLog(@"SignalProtocol (%d): %@", level, [NSString stringWithUTF8String:message]);
#endif
}
