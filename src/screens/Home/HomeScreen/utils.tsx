import {Alert, AppState, Image, Platform, StatusBar} from 'react-native';
import ShareReceiver from '@/modules/share-receiver';
import CommonNative from '@/modules/common-native';
import {createPreview} from '@/src/actions/utils/uploading';
import {photosPermission} from '@/src/utils/permissions';
import {checkNotifications} from 'react-native-permissions';
import NetInfo, {NetInfoState} from '@react-native-community/netinfo';
import {firebase} from '@react-native-firebase/database';
import Keychain from '@sticknet/react-native-keychain';
import DeviceInfo from 'react-native-device-info';
import {initConnection, Purchase, purchaseErrorListener, purchaseUpdatedListener} from 'react-native-iap';
import Config from 'react-native-config';
import {NavigationProp, RouteProp} from '@react-navigation/native';
import {basicLimit, bgNotif, commonInitProps, globalData} from '@/src/actions/globalVariables';
import NotificationListener from '@/src/actions/notifications/NotificationListener';
import {stickProtocolHandlers as SPH} from '@/src/actions/SPHandlers';
import StickProtocol from '@/modules/stick-protocol';
import {getAppSettings} from '@/src/utils/common';
import {applyIdentityMode, isIdentityMode} from '@/src/actions/auth';
import axios from '@/src/actions/myaxios';
import {URL} from '@/src/actions/URL';
import registerForNotifications from '@/src/actions/notifications/registerForNotifications';
import {IApplicationState, TGroup, TUser} from '@/src/types';
import {ICommonActions} from '@/src/actions/common';
import {IAuthActions} from '@/src/actions/auth';
import {IAppActions} from '@/src/actions/app';
import {IIAPActions} from '@/src/actions/iap';
import {IVaultActions} from '@/src/actions/vault';
import {ICreateActions} from '@/src/actions/create';
import {IUsersActions} from '@/src/actions/users';
import {IStickRoomActions} from '@/src/actions/stick-room';

const bundleId = DeviceInfo.getBundleId();

export interface ICommonInitializationsProps
    extends ICommonActions,
        IAuthActions,
        IAppActions,
        IIAPActions,
        IVaultActions,
        ICreateActions,
        IUsersActions,
        IStickRoomActions {
    route: RouteProp<any, any>;
    user: TUser | null;
    navigation: NavigationProp<any>;
    initComplete: boolean;
    secondPreKeysSet: any;
    finishedRegistration: boolean;
    requestSavePasswordCount: number;
    // appTemp: any;
    finishedTransactions: any;
    fetchUser: any;
    groups: Record<string, TGroup>;
    connections: Record<string, TUser>;
    isConnected?: boolean;
    isBasic: boolean;
    appTemp: IApplicationState['appTemp'];
    seenPasswordModal: boolean;
}

const commonInitializations = async (
    props: ICommonInitializationsProps,
    callback = () => {},
    messagesCallback = () => {},
) => {
    if (!props.user) {
        Alert.alert('You are not logged in!!');
        // props.logout({
        //     callback: async () => {
        //         await props.navigation.navigate('HomeTab', {screen: 'Authentication', merge: true});
        //         props.navigation.reset({index: 0, routes: [{name: 'Profile'}]});
        //         props.navigation.reset({index: 0, routes: [{name: 'Authentication'}]});
        //     },
        // });
        return;
    }
    if (Platform.OS === 'android') {
        setTimeout(() => {
            StatusBar.setBarStyle('dark-content');
        }, 1000);
    }
    AppState.addEventListener('change', async (state) => {
        const {status} = await checkNotifications();
        props.dispatchNotificationsPermission({value: status});
        props.dispatchAppState({appCurrentState: state});
        if (state === 'active' && bgNotif.data) {
            // called when opening BACKGROUND notification on Android
            commonInitProps.notificationListener.onNotif(bgNotif.data);
            bgNotif.data = null;
        }
        if (state === 'active') checkShareExtension(props);
    });
    NetInfo.addEventListener((state) => handleConnectivityChange(state, props));
    // The native library holds no account although the app believes it is logged in: the key database was reset
    // (a device migration or a keystore reset left it unreadable) and the keys come back from the server at login.
    if (props.finishedRegistration && !(await StickProtocol.checkRegistration())) {
        Alert.alert(
            'Please log in again',
            'The encryption keys on this device need to be restored from your account backup.',
        );
        await props.logout({callback: () => props.navigation.navigate('Authentication')});
        return;
    }
    // The PreKeys the login left for later, decrypted in batches now that the home screen is up (actions/common).
    if (!props.initComplete && props.secondPreKeysSet) {
        props.decryptPreKeys({keys: props.secondPreKeysSet});
    }
    // The handlers report an identity change here; the modal lets the user verify or accept it. One modal per
    // session: the first contact reported opens it, contacts reported while it is open are counted in it, and after
    // it is dismissed nothing more is shown until the next start (each contact's code is on their profile). A fresh
    // login meets every contact's keys again, so a flood of modals is otherwise what the user sees.
    globalData.onIdentityChanged = (userId: string, status: 'changed' | 'invalid') => {
        const report = globalData.identityChangeReport;
        if (!report) {
            globalData.identityChangeReport = {userId, status, others: [], dismissed: false};
            props.dispatchAppTempProperty({identityChange: {userId, status, others: []}});
        } else if (!report.dismissed && report.userId !== userId && !report.others.includes(userId)) {
            report.others = [...report.others, userId];
            props.dispatchAppTempProperty({
                identityChange: {userId: report.userId, status: report.status, others: report.others},
            });
        }
    };
    // The server activated a rotated identity key that this device then could not activate: the device's keys no
    // longer match the account's, and a login restores them from the server.
    globalData.onRotationCommitFailed = async () => {
        Alert.alert('Please log in again', 'Your encryption keys were updated and need to be restored on this device.');
        await props.logout({callback: () => props.navigation.navigate('Authentication')});
    };
    if (!props.route?.params?.loggedIn || !props.groups) {
        await props.setUpSPH({userId: props.user.id, oneTimeId: props.user.oneTimeId});
        props.refreshUser({isGeneratingKeys: props.appTemp.isGeneratingKeys, callback: messagesCallback});
    }
    if (props.user && props.finishedRegistration) {
        initializations(props);
    }
    firebase.messaging().onTokenRefresh(async () => {
        Keychain.resetGenericPassword({service: `${bundleId}.fcm_token`});
        if (props.user && props.finishedRegistration) {
            registerForNotifications();
        }
    });
    initIAP(props);
    setTimeout(() => {
        globalData.tabBarDisplay = 'flex';
        props.navigation.setParams({tabBarDisplay: 'flex'});
    }, 0);
    props.dispatchAppTempProperty({finishedCommonInits: true});
    callback();
};

const initIAP = async (props: ICommonInitializationsProps) => {
    // TODO: fetch subscription earlier
    await initConnection();
    setTimeout(() => props.fetchSubscriptions(), 3000);
    commonInitProps.purchaseUpdateSubscription = purchaseUpdatedListener((purchase: Purchase) => {
        if (!purchase) return;
        const transactionId = purchase.transactionId;
        if (purchase.purchaseToken && !props.finishedTransactions.transactions.includes(transactionId)) {
            if (__DEV__ && new Date().getTime() - props.finishedTransactions.lastVerified < 10000000) {
                return;
            }
            props.verifyReceipt({
                purchase,
                callback: () => {
                    props.navigation.goBack();
                },
            });
        }
    });

    commonInitProps.purchaseErrorSubscription = purchaseErrorListener((error) => {
        if (!error.message.includes('SKErrorDomain')) Alert.alert('An error has occurred', error.message);
    });
};

const handleConnectivityChange = (state: NetInfoState, props: ICommonInitializationsProps) => {
    props.connectionChange({isConnected: state.isConnected as boolean});
    if (state.isConnected && commonInitProps.needsInitializing) {
        initializations(props);
        commonInitProps.needsInitializing = false;
    } else setTimeout(() => props.refreshDone(), 5000);
};

/**
 * The share targets (iOS ShareExtension, Android ShareToChat/ShareToVault activities) store the items the user
 * picked in another app and then open the app. Pick them up here, route to the vault upload or the chat target
 * picker, and clear the entry.
 */
const checkShareExtension = async (props: ICommonInitializationsProps) => {
    const raw = await ShareReceiver.readSharedItems();
    if (!raw) return;
    await ShareReceiver.clearSharedItems();
    let response: {assets: any[]; context: string};
    try {
        response = JSON.parse(raw);
    } catch (e) {
        return;
    }
    const {assets, context} = response;
    if (!assets || assets.length === 0) {
        photosPermission();
        return;
    }
    let isPreviewable = true;
    if (context === 'chat') {
        await Promise.all(
            assets.map(async (asset: any) => {
                const hasPreview = asset.type?.startsWith('image') || asset.type?.startsWith('video');
                if (!hasPreview) isPreviewable = false;
                if (hasPreview && !asset.width) {
                    // Android cannot measure a video from its URI: make the preview frame first and measure that.
                    if (Platform.OS === 'android' && asset.type?.startsWith('video')) {
                        try {
                            await createPreview(asset, await CommonNative.generateUUID(), false);
                        } catch (e) {
                            console.warn('checkShareExtension: no preview for shared video', e);
                        }
                    }
                    const measureUri =
                        Platform.OS === 'android' && asset.type?.startsWith('video') ? asset.previewUri : asset.uri;
                    if (!measureUri) return;
                    await new Promise<void>((resolve) =>
                        Image.getSize(
                            measureUri,
                            (w, h) => {
                                asset.width = w;
                                asset.height = h;
                                resolve();
                            },
                            () => resolve(),
                        ),
                    );
                }
            }),
        );
    }
    if (context === 'vault') {
        globalData.targetTab = 'Files';
        props.navigation.navigate('VaultTab', {screen: 'Vault'});
        props.uploadVaultFiles({assets, isBasic: props.isBasic, folderId: 'home'});
    } else if (context === 'chat') {
        props.navigation.navigate('ChatsTab', {
            screen: 'SelectTargets',
            params: {isPreviewable, fromOutsideChat: true},
        });
        props.selectPhotos({photos: assets});
    }
};

const initializations = async (props: ICommonInitializationsProps) => {
    if (!props.isConnected) {
        commonInitProps.needsInitializing = true;
        return;
    }
    const {status} = await axios.get(`${URL}/api/ping-server/`);
    if (status !== 200) {
        commonInitProps.needsInitializing = true;
        props.dispatchAppTempProperty({isServerDown: true});
        return;
    }
    // @ts-ignore
    commonInitProps.notificationListener = new NotificationListener(props);
    commonInitProps.notificationListener.startListeners();
    checkShareExtension(props);
    // The identity mode the server serves decides what an identity change does (warn at release, enforce by
    // configuration later), read with the version floor.
    try {
        const settings = await getAppSettings();
        if (isIdentityMode(settings.identityMode)) await applyIdentityMode(settings.identityMode);
    } catch (error) {
        // Offline or an older server: the last mode the server served stays in force (applied in setUpSPH).
    }
    // Everything fetched here is decrypted before the keys are rotated.
    await props.fetchConnections();
    await props.fetchHomeItems();
    checkForInitialUrl(props);
    // dynamicLinks().onLink((payload) => handleDynamicLink(payload, props));
    // @ts-ignore
    await SPH.refreshIdentityKey();
    // @ts-ignore
    await SPH.refreshSignedPreKey();
    setTimeout(() => checkPermissions(props), 1000);
    setTimeout(() => checkOverLimit(props), 2000);
};

const checkPermissions = async (props: ICommonInitializationsProps) => {
    if (Config.TESTING === '1') return;
    if (
        !props.user?.ethereumAddress &&
        Platform.OS === 'android' &&
        props.route?.params &&
        props.route?.params?.showPassModal
    ) {
        props.toggleModal({modalName: 'password', isVisible: true});
        return;
    }
    if (
        !props.user?.ethereumAddress &&
        Platform.OS === 'android' &&
        !props.user?.hasPasswordKey &&
        props.requestSavePasswordCount < 2 &&
        !props.appTemp?.justRequestedSavePassword
    ) {
        props.requestedSavePassword();
        props.toggleModal({modalName: 'password', isVisible: true});
        return;
    }
    if (!props.user?.ethereumAddress && Platform.OS === 'ios' && !props.seenPasswordModal) {
        props.showedPasswordModal();
        props.toggleModal({modalName: 'password', isVisible: true});
        return;
    }
    const {status} = await checkNotifications();
    props.dispatchNotificationsPermission({value: status});
    if (props.route?.params?.loggedIn) {
        props.navigation.setParams({loggedIn: false, justRegistered: false});
    }
};

const checkForInitialUrl = async (props: ICommonInitializationsProps) => {
    // const initialDynamicLink = await dynamicLinks().getInitialLink();
    // const initialUrl: string | null = initialDynamicLink?.url || (await Linking.getInitialURL());
    // if (initialUrl) {
    //     const decodedUrl: string = decodeURIComponent(initialUrl);
    //     const dynamicLink = initialDynamicLink || {
    //         url: decodedUrl,
    //         minimumAppVersion: '',
    //         utmParameters: {},
    //     };
    //     handleDynamicLink(dynamicLink, props);
    // }
};

// const handleDynamicLink = async (
//     payload: FirebaseDynamicLinksTypes.DynamicLink,
//     props: ICommonInitializationsProps,
// ) => {
//     const {url} = payload;
//     if (url.includes('groupId')) {
//         const groupId = getParameterByName('groupId', url) as string;
//         const displayName = getParameterByName('displayName', url) as string;
//         if (!props.groups?.[groupId]) {
//             const config = {headers: {Authorization: globalData.token}};
//             const verificationId = getParameterByName('verificationId', url);
//             const body = {
//                 verificationId,
//                 groupId,
//             };
//             const {data} = await axios.post(`${URL}/api/verify-group-link/`, body, config);
//             if (data.verified) {
//                 const groupLink = {
//                     verificationId,
//                     linkApproval: data.linkApproval,
//                     id: groupId,
//                     displayName: displayName.replace('+', ' '),
//                     membersCount: getParameterByName('membersCount', url),
//                 };
//                 props.toggleModal({modalName: 'groupLink', isVisible: groupLink});
//             } else Alert.alert('This group link is not active anymore!');
//         } else {
//             Alert.alert(`You are already a member of the group: ${displayName}`);
//         }
//     } else if (url.includes('userId')) {
//         const userId = getParameterByName('userId', url) as string;
//         if (!props.connections?.[userId]) {
//             props.fetchUser({id: userId}, false, (user: TUser) =>
//                 props.toggleModal({modalName: 'userLink', isVisible: user}),
//             );
//         }
//     }
// };

const checkOverLimit = (props: ICommonInitializationsProps) => {
    if (
        props.user &&
        props.user.subscriptionExpiring &&
        props.user.vaultStorage + props.user.chatStorage > basicLimit
    ) {
        Alert.alert(
            'Your Vault is full',
            'Kindly take notice that storage in excess of the basic limit after 14 days of canceling your subscription, will be deleted.',
        );
    }
};

export {commonInitializations, checkPermissions};
