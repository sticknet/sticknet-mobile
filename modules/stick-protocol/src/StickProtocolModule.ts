import {NativeModule, requireNativeModule} from 'expo';
import {Platform} from 'react-native';
import {StickProtocolModuleEvents, TIdentityStatus, TTrustedIdentity} from './StickProtocol.types';

/** An object or array argument as the native side receives it: the value itself on iOS, JSON text on Android. */
type NativeObject = object | string;

declare class NativeStickProtocolModule extends NativeModule<StickProtocolModuleEvents> {
    // Initialization & Database
    initialize(userId: string, password: string): Promise<any>;
    /** False means the login failed (wrong password, malformed or altered bundle); the device is left as it was. */
    reInitialize(bundle: NativeObject, password: string, userId: string): Promise<boolean>;
    resetDatabase(): Promise<void>;
    checkRegistration(): Promise<boolean>;

    // Key backup format v2
    needsBackupUpgrade(): Promise<boolean>;
    upgradeKeyCiphers(bundle: NativeObject, password: string): Promise<any>;
    backupUpgradeDone(): Promise<void>;
    unlock(): Promise<boolean>;

    // Password change: re-seal the server's full key bundle and the Vault ciphers, then commit once accepted
    reEncryptKeys(password: string): Promise<any>;
    reEncryptKeyBundle(bundle: NativeObject, currentPassword: string, newPassword: string): Promise<any>;
    reEncryptCiphers(ciphers: NativeObject, currentPass: string, newPass: string): Promise<any>;
    commitPasswordChange(newPassword: string): Promise<boolean>;
    abandonPasswordChange(): Promise<void>;

    // Identity trust (server/IDENTITY_CHAIN.md)
    /** `priorIdentityKeys`: the contact's keys the chain does not reach, as the server serves them beside it (library 1.3.3 / iOS 1.3.5). */
    trustIdentity(userId: string, chain: NativeObject, priorIdentityKeys: NativeObject): Promise<TIdentityStatus>;
    acceptIdentity(userId: string, chain: NativeObject): Promise<boolean>;
    pendingIdentityChanges(): Promise<Array<{userId: string; key: string}>>;
    trustedIdentity(userId: string): Promise<TTrustedIdentity | null>;
    setIdentityVerified(userId: string, verified: boolean): Promise<void>;
    /** `theirRoot`: a candidate root (base64) to compute the code for instead of the pinned one. */
    safetyNumber(ownChain: NativeObject, userId: string, theirRoot?: string | null): Promise<string | null>;
    getRemoteIdentityKey(oneTimeId: string): Promise<string | null>;
    commitIdentityKeyRotation(): Promise<boolean>;

    // Pre-Keys & DSKs
    generatePreKeys(nextPreKeyId: number, count: number): Promise<any[]>;
    decryptPreKeys(preKeys: NativeObject): Promise<boolean>;
    decryptDSKs(DSKs: NativeObject): Promise<boolean>;

    // Pairwise Sessions
    initPairwiseSession(bundle: NativeObject): Promise<void>;
    pairwiseSessionExists(oneTimeId: string): Promise<boolean>;
    encryptTextPairwise(userId: string, text: string): Promise<string | null>;
    decryptTextPairwise(oneTimeId: string, cipher: string): Promise<string | null>;
    encryptFilePairwise(userId: string, filePath: string): Promise<any>;
    decryptFilePairwise(
        senderId: string,
        filePath: string,
        cipher: string,
        size: number,
        outputPath: string,
    ): Promise<string | null>;

    // Sticky Sessions
    createStickySession(userId: string, stickId: string): Promise<any | null>;
    initStickySession(senderId: string, stickId: string, cipherSenderKey: string, identityKeyId: number): Promise<void>;
    initStandardGroupSession(senderId: string, chatId: string, cipherSenderKey: string, identityKeyId?: number | null): Promise<void>;
    sessionExists(senderId: string, stickId: string): Promise<boolean>;
    getSenderKey(senderId: string, targetId: string, stickId: string, isSticky: boolean): Promise<string | null>;
    reinitMyStickySession(userId: string, senderKey: NativeObject): Promise<boolean>;
    getChainStep(userId: string, stickId: string): Promise<number>;
    ratchetChain(userId: string, stickId: string, steps: number): Promise<boolean>;

    // Encryption / Decryption - Text
    encryptText(senderId: string, stickId: string, text: string, isSticky: boolean): Promise<string | null>;
    decryptText(senderId: string, stickId: string, cipher: string, isSticky: boolean): Promise<string | null>;

    // Encryption / Decryption - Files
    encryptFile(senderId: string, stickId: string, filePath: string, isSticky: boolean, type: string): Promise<any>;
    decryptFile(
        senderId: string,
        stickId: string,
        filePath: string,
        cipher: string,
        size: number,
        outputPath: string,
        isSticky: boolean,
    ): Promise<any>;

    // Key Management
    refreshSignedPreKey(): Promise<any | null>;
    refreshIdentityKey(): Promise<any | null>;

    // Password Management
    createPasswordHash(password: string, salt: string): Promise<string>;
    createNewPasswordHash(password: string): Promise<any>;
    recoverPassword(userId: string): Promise<string | null>;
    updateKeychainPassword(password: string): Promise<void>;

    // Vault Encryption / Decryption
    encryptFileVault(filePath: string, type: string): Promise<any>;
    decryptFileVault(filePath: string, cipher: string, size: number, outputPath: string): Promise<any>;
    encryptTextVault(text: string): Promise<string | null>;
    decryptTextVault(cipher: string): Promise<string>;

    // Listeners (iOS specific)
    registerPhotoLibraryListener(): void;
}

const nativeModule = requireNativeModule<NativeStickProtocolModule>('StickProtocol');

/**
 * Object and array arguments cross to Android as JSON text, which the Kotlin module parses. Expo's Android
 * converter for untyped values ("Any") rejects a null nested inside an array or object, and the server's bundles
 * carry such nulls: a key chain's first entry has no signature or predecessor, a sender key may name no PreKey.
 * The call then failed before any native code ran, which left registration on its progress screen and turned
 * every login into a refused one. iOS converts nulls and takes the objects as they are.
 */
export const toNative = (value: object): NativeObject => (Platform.OS === 'android' ? JSON.stringify(value) : value);

const StickProtocolModule = {
    // Initialization & Database
    initialize: nativeModule.initialize.bind(nativeModule),
    reInitialize: (bundle: object, password: string, userId: string): Promise<boolean> =>
        nativeModule.reInitialize(toNative(bundle), password, userId),
    resetDatabase: nativeModule.resetDatabase.bind(nativeModule),
    checkRegistration: nativeModule.checkRegistration.bind(nativeModule),

    // Key backup format v2
    needsBackupUpgrade: nativeModule.needsBackupUpgrade.bind(nativeModule),
    upgradeKeyCiphers: (bundle: object, password: string): Promise<any> =>
        nativeModule.upgradeKeyCiphers(toNative(bundle), password),
    backupUpgradeDone: nativeModule.backupUpgradeDone.bind(nativeModule),
    unlock: nativeModule.unlock.bind(nativeModule),

    // Password change
    reEncryptKeys: nativeModule.reEncryptKeys.bind(nativeModule),
    reEncryptKeyBundle: (bundle: object, currentPassword: string, newPassword: string): Promise<any> =>
        nativeModule.reEncryptKeyBundle(toNative(bundle), currentPassword, newPassword),
    reEncryptCiphers: (ciphers: object, currentPass: string, newPass: string): Promise<any> =>
        nativeModule.reEncryptCiphers(toNative(ciphers), currentPass, newPass),
    commitPasswordChange: nativeModule.commitPasswordChange.bind(nativeModule),
    abandonPasswordChange: nativeModule.abandonPasswordChange.bind(nativeModule),

    // Identity trust
    trustIdentity: (userId: string, chain: object[], priorIdentityKeys: object[] = []): Promise<TIdentityStatus> =>
        nativeModule.trustIdentity(userId, toNative(chain), toNative(priorIdentityKeys ?? [])),
    acceptIdentity: (userId: string, chain: object[]): Promise<boolean> =>
        nativeModule.acceptIdentity(userId, toNative(chain)),
    pendingIdentityChanges: nativeModule.pendingIdentityChanges.bind(nativeModule),
    trustedIdentity: nativeModule.trustedIdentity.bind(nativeModule),
    setIdentityVerified: nativeModule.setIdentityVerified.bind(nativeModule),
    safetyNumber: (ownChain: object[], userId: string, theirRoot: string | null = null): Promise<string | null> =>
        nativeModule.safetyNumber(toNative(ownChain), userId, theirRoot),
    getRemoteIdentityKey: nativeModule.getRemoteIdentityKey.bind(nativeModule),
    commitIdentityKeyRotation: nativeModule.commitIdentityKeyRotation.bind(nativeModule),

    // Pre-Keys & DSKs
    generatePreKeys: nativeModule.generatePreKeys.bind(nativeModule),
    decryptPreKeys: (preKeys: object[]): Promise<boolean> => nativeModule.decryptPreKeys(toNative(preKeys)),
    decryptDSKs: (DSKs: object[]): Promise<boolean> => nativeModule.decryptDSKs(toNative(DSKs)),

    // Pairwise Sessions
    initPairwiseSession: (bundle: object): Promise<void> => nativeModule.initPairwiseSession(toNative(bundle)),
    pairwiseSessionExists: nativeModule.pairwiseSessionExists.bind(nativeModule),

    encryptTextPairwise(userId: string, text: string): Promise<string | null> | null {
        if (!userId || !text) return null;
        return nativeModule.encryptTextPairwise(userId, text);
    },

    decryptTextPairwise(senderId: string, cipher: string): Promise<string | null> | null {
        if (!senderId || !cipher) return null;
        return nativeModule.decryptTextPairwise(senderId, cipher);
    },

    encryptFilePairwise(filePath: string, userId: string): Promise<any> | null {
        if (!filePath || !userId) return null;
        return nativeModule.encryptFilePairwise(userId, filePath);
    },

    decryptFilePairwise(
        senderId: string,
        filePath: string,
        secret: string,
        size: string,
        outputPath: string,
    ): Promise<string | null> | null {
        if (!senderId || !filePath || !secret) return null;
        return nativeModule.decryptFilePairwise(senderId, filePath, secret, parseInt(size, 10), outputPath);
    },

    // Sticky Sessions
    createStickySession: nativeModule.createStickySession.bind(nativeModule),

    sessionExists(senderId: string, stickId: string): boolean | Promise<boolean> {
        if ((!senderId || !stickId) && !__DEV__) return true;
        return nativeModule.sessionExists(senderId, stickId);
    },

    getSenderKey: nativeModule.getSenderKey.bind(nativeModule),

    initStickySession(
        senderId: string,
        stickId: string,
        cipherSenderKey: string,
        identityKeyId: number,
    ): Promise<void> | null {
        if ((!senderId || !stickId || !cipherSenderKey) && !__DEV__) return null;
        return nativeModule.initStickySession(senderId, stickId, cipherSenderKey, identityKeyId);
    },

    initStandardGroupSession(
        senderId: string,
        chatId: string,
        cipherSenderKey: string,
        identityKeyId: number | null = null,
    ): Promise<void> | null {
        if ((!senderId || !chatId || !cipherSenderKey) && !__DEV__) return null;
        return nativeModule.initStandardGroupSession(senderId, chatId, cipherSenderKey, identityKeyId);
    },

    reinitMyStickySession(userId: string, senderKey: object): Promise<boolean> | null {
        if (!userId || !senderKey) return null;
        return nativeModule.reinitMyStickySession(userId, toNative(senderKey));
    },

    getChainStep: nativeModule.getChainStep.bind(nativeModule),
    ratchetChain: nativeModule.ratchetChain.bind(nativeModule),

    // Encryption / Decryption - Text
    encryptText(senderId: string, stickId: string, text: string, isSticky = true): Promise<string | null> | null {
        if (!senderId || !stickId || !text) return null;
        return nativeModule.encryptText(senderId, stickId, text, isSticky);
    },

    decryptText(senderId: string, stickId: string, cipher: string, isSticky = true): Promise<string | null> | null {
        if (!senderId || !stickId || !cipher) return null;
        return nativeModule.decryptText(senderId, stickId, cipher, isSticky);
    },

    // Encryption / Decryption - Files
    encryptFile(senderId: string, stickId: string, filePath: string, isSticky = true, type = ''): Promise<any> | null {
        if (!senderId || !stickId || !filePath) return null;
        return nativeModule.encryptFile(senderId, stickId, filePath, isSticky, type);
    },

    decryptFile(
        senderId: string,
        stickId: string,
        filePath: string,
        secret: string,
        size: string,
        outputPath: string,
        isSticky = true,
    ): Promise<any> | null {
        if (!senderId || !stickId || !filePath || !secret) return null;
        return nativeModule.decryptFile(senderId, stickId, filePath, secret, parseInt(size, 10), outputPath, isSticky);
    },

    // Key Management
    refreshSignedPreKey: nativeModule.refreshSignedPreKey.bind(nativeModule),
    refreshIdentityKey: nativeModule.refreshIdentityKey.bind(nativeModule),

    // Password Management
    createPasswordHash: nativeModule.createPasswordHash.bind(nativeModule),
    createNewPasswordHash: nativeModule.createNewPasswordHash.bind(nativeModule),
    recoverPassword: nativeModule.recoverPassword.bind(nativeModule),
    updateKeychainPassword: nativeModule.updateKeychainPassword.bind(nativeModule),

    // Vault Encryption / Decryption
    encryptFileVault: nativeModule.encryptFileVault.bind(nativeModule),

    decryptFileVault(filePath: string, cipher: string, size: string, outputPath: string): Promise<any> {
        return nativeModule.decryptFileVault(filePath, cipher, parseInt(size, 10), outputPath);
    },

    encryptTextVault: nativeModule.encryptTextVault.bind(nativeModule),
    decryptTextVault: nativeModule.decryptTextVault.bind(nativeModule),

    // Listeners (iOS specific)
    registerPhotoLibraryListener: nativeModule.registerPhotoLibraryListener?.bind(nativeModule),

    // Event methods
    addListener: nativeModule.addListener?.bind(nativeModule),
    removeAllListeners: nativeModule.removeAllListeners?.bind(nativeModule),
};

export default StickProtocolModule;
