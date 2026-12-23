import {NativeModule, requireOptionalNativeModule} from 'expo';

declare class ShareReceiverNativeModule extends NativeModule {
    /** JSON written by the share target ({context: 'chat' | 'vault', assets: [...]}) or null. */
    readSharedItems(): Promise<string | null>;
    clearSharedItems(): Promise<void>;
}

// Optional so a build made before the module was linked (or a platform without it) still starts;
// the share hand-off is then simply unavailable.
const native = requireOptionalNativeModule<ShareReceiverNativeModule>('ShareReceiver');

const ShareReceiver = {
    readSharedItems: async (): Promise<string | null> => {
        if (!native) {
            console.warn('ShareReceiver native module is not linked; run pod install / rebuild');
            return null;
        }
        return native.readSharedItems();
    },
    clearSharedItems: async (): Promise<void> => {
        await native?.clearSharedItems();
    },
};

export default ShareReceiver;
