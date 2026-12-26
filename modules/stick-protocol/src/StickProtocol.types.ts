import type {StyleProp, ViewStyle} from 'react-native';

export type OnLoadEventPayload = {
    url: string;
};

export type StickProtocolModuleEvents = {
    KeysProgress: (keysEvent: {progress: number; total: number}) => void;
};

/** The native library's verdict on a contact's identity key chain (server/IDENTITY_CHAIN.md). */
export type TIdentityStatus = 'pinned' | 'trusted' | 'changed' | 'invalid';

/** What the device trusts about a contact: keys base64. */
export type TTrustedIdentity = {root: string; lastSeen: string; pending?: string; verified: boolean};

export type ChangeEventPayload = {
    value: string;
};

export type StickProtocolViewProps = {
    url: string;
    onLoad: (event: {nativeEvent: OnLoadEventPayload}) => void;
    style?: StyleProp<ViewStyle>;
};
