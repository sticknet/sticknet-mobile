import AsyncStorage from '@react-native-async-storage/async-storage';
import {waitFor} from '@testing-library/react-native';
import MockAdapter from 'axios-mock-adapter';
import {Alert} from 'react-native';
import axios from 'axios';
import state from '@/src/actions/test_data/state.json';
import axiosMock from '@/src/actions/test_data/axiosMock';
import configureStore from '@/src/store';
import {auth} from '..';
import {authInitialState} from '@/src/reducers/auth';
import {fetchedInitialState} from '@/src/reducers/fetched';
import {appInitialState} from '@/src/reducers/app';
import {appTempInitialState} from '@/src/reducers/appTemp';
import {URL} from '@/src/actions/URL';
import {globalData} from '@/src/actions/globalVariables';

describe('auth.js actions functions', () => {
    let store: ReturnType<typeof configureStore>['store'];
    let mock: MockAdapter;
    process.env.LOCAL_TEST = 'true';
    const initialAuthState = {...state, auth: {...state.auth, finishedRegistration: false, user: null}};

    beforeEach(() => {
        axiosMock();
        const config = configureStore(state);
        store = config.store;
    });

    test('requestEmailCode()', async () => {
        const config = configureStore(initialAuthState);
        store = config.store;

        expect(store.getState().app.email).toBe('');

        const func = auth.requestEmailCode({email: 'test@test.com', callback: jest.fn()});
        await waitFor(() => func(store.dispatch));

        expect(store.getState().app.email).toBe('test@test.com');
    });

    test('verifyEmailCode()', async () => {
        const config = configureStore(initialAuthState);
        store = config.store;

        expect(store.getState().auth.user).toBeNull();

        const func = auth.verifyEmailCode({
            email: 'test@test.com',
            code: '123456',
            loginCallback: jest.fn(),
            registerCallback: jest.fn(),
            newPassCallback: jest.fn(),
        });
        await waitFor(() => func(store.dispatch));

        expect(store.getState().auth.user.id).toBe('abc');
    });

    test('register()', async () => {
        const config = configureStore({
            ...state,
            groups: {},
            auth: {...state.auth, finishedRegistration: false, user: null},
        });
        store = config.store;

        expect(store.getState().auth.user).toBeNull();
        expect(store.getState().groups).toStrictEqual({});

        const func = auth.register({});
        await waitFor(() => func(store.dispatch));

        const updatedState = store.getState();
        expect(updatedState.auth.user.id).toBe('userX');
        expect(updatedState.auth.user.email).toBe('test@test.com');
        expect(updatedState.groups.groupX).toBeTruthy();
        const userId = await AsyncStorage.getItem('@userId');
        expect(userId).toBe('userX');
    });

    test('login() - case: incorrect password', async () => {
        const config = configureStore(initialAuthState);
        store = config.store;
        mock = new MockAdapter(axios);
        mock.onPost(`${URL}/api/login/`).reply(200, {correct: false});

        expect(store.getState().errors.passwordError).toBeNull();

        const func = auth.login({password: 'password', method: 'email', authId: 'test@test.com', callback: jest.fn()});
        await waitFor(() => func(store.dispatch));

        expect(store.getState().errors.passwordError).toBe('Incorrect password!');
        expect(store.getState().auth.user).toBeNull();
    });

    test('login() - case: too many attempts', async () => {
        const config = configureStore(initialAuthState);
        store = config.store;
        mock = new MockAdapter(axios);
        mock.onPost(`${URL}/api/login/`).reply(200, {correct: false, blocked: true, blockTime: 10});

        expect(store.getState().errors.passwordError).toBeNull();

        let isTitleCorrect = false;
        let isMessageCorrect = false;
        jest.spyOn(Alert, 'alert').mockImplementation(async (title, message) => {
            isTitleCorrect = title === 'Temporarily Blocked!';
            isMessageCorrect =
                message ===
                'Due to too many login attempts, we have temporarily blocked this account. Try again in 10 minutes.';
        });

        const func = auth.login({password: 'password', method: 'email', authId: 'test@test.com', callback: jest.fn()});
        await waitFor(() => func(store.dispatch));

        expect(isTitleCorrect).toBe(true);
        expect(isMessageCorrect).toBe(true);
    });

    test('login() - case: the keys do not verify on the device', async () => {
        // A bundle that does not decrypt or verify (wrong password, a row the server altered) is a failed login:
        // no account is kept, the token is dropped, the user is told.
        const config = configureStore(initialAuthState);
        store = config.store;
        mock = new MockAdapter(axios);
        mock.onPost(`${URL}/api/login/`).reply(200, {
            correct: true,
            token: 'tok',
            user: {...state.auth.user, id: 'abc', oneTimeId: 'otid'},
            bundle: {identityKeys: [], signedPreKeys: [], preKeys: [], DSKs: [], localId: 1, oneTimeId: 'otid'},
        });
        const StickProtocol = require('@/modules/stick-protocol').default;
        const reInitialize = jest.spyOn(StickProtocol, 'reInitialize').mockResolvedValue(false);
        const alert = jest.spyOn(Alert, 'alert').mockImplementation(() => {});

        const func = auth.login({password: 'password', method: 'email', authId: 'test@test.com', callback: jest.fn()});
        await waitFor(() => func(store.dispatch));

        expect(reInitialize).toHaveBeenCalled();
        expect(alert.mock.calls[0][0]).toBe('Your keys could not be verified');
        expect(store.getState().auth.user).toBeNull();
        expect(store.getState().auth.finishedRegistration).toBe(false);
        expect(globalData.token).toBeNull();
        reInitialize.mockRestore();
    });

    test('changePassword() - fetches the full key set, re-seals keys and Vault, commits only on success', async () => {
        const StickProtocol = require('@/modules/stick-protocol').default;
        mock = new MockAdapter(axios);
        const bundle = {identityKeys: [{id: 1, cipher: 'c', salt: 's', public: 'p'}], signedPreKeys: [], preKeys: []};
        mock.onPost(`${URL}/api/fetch-key-bundle/`).reply(200, {verified: true, bundle});
        mock.onGet(`${URL}/api/fetch-all-vault-cipher/`).reply(200, {
            filesCipher: [{id: 1, cipher: 'fc'}],
            notesCipher: [],
            profile: {},
        });
        mock.onPost(`${URL}/api/change-password/`).reply(200, {success: true});
        const reEncryptKeyBundle = jest
            .spyOn(StickProtocol, 'reEncryptKeyBundle')
            .mockResolvedValue({identityKeys: [{id: 1, cipher: 'c2', salt: 's2'}], signedPreKeys: [], preKeys: []});
        const reEncryptCiphers = jest.spyOn(StickProtocol, 'reEncryptCiphers').mockResolvedValue({filesCipher: [{id: 1, cipher: 'fc2'}], notesCipher: [], profile: {}});
        const createNewPasswordHash = jest.spyOn(StickProtocol, 'createNewPasswordHash').mockResolvedValue({salt: 'ns', hash: 'nh'});
        const commit = jest.spyOn(StickProtocol, 'commitPasswordChange').mockResolvedValue(true);
        const abandon = jest.spyOn(StickProtocol, 'abandonPasswordChange').mockResolvedValue(undefined);
        const callback = jest.fn();

        await waitFor(() => auth.changePassword({currentPass: 'old', newPass: 'new', callback})(store.dispatch));

        expect(reEncryptKeyBundle).toHaveBeenCalledWith(bundle, 'old', 'new');
        expect(reEncryptCiphers).toHaveBeenCalledWith({filesCipher: [{id: 1, cipher: 'fc'}], notesCipher: [], profile: {}}, 'old', 'new');
        const change = mock.history.post.find((call) => call.url === `${URL}/api/change-password/`)!;
        const body = JSON.parse(change.data);
        expect(body.keys.identityKeys[0].cipher).toBe('c2');
        expect(body.keys.newPass).toBe('nh');
        expect(body.keys.newSalt).toBe('ns');
        expect(body.vaultCipher.filesCipher[0].cipher).toBe('fc2');
        expect(commit).toHaveBeenCalledWith('new');
        expect(abandon).not.toHaveBeenCalled();
        expect(callback).toHaveBeenCalled();

        // A refused change leaves the device as it was: nothing committed, the prepared target dropped.
        commit.mockClear();
        mock.onPost(`${URL}/api/change-password/`).reply(200, {success: false, reason: 'incomplete'});
        const alert = jest.spyOn(Alert, 'alert').mockImplementation(() => {});
        await waitFor(() => auth.changePassword({currentPass: 'old', newPass: 'new', callback: jest.fn()})(store.dispatch));
        expect(commit).not.toHaveBeenCalled();
        expect(abandon).toHaveBeenCalled();
        expect(alert.mock.calls.pop()![1]).toContain('could not be covered');

        // A wrong current password is answered by the key fetch and nothing is re-encrypted.
        reEncryptKeyBundle.mockClear();
        mock.onPost(`${URL}/api/fetch-key-bundle/`).reply(200, {verified: false, blocked: false, blockTime: 0});
        await waitFor(() => auth.changePassword({currentPass: 'wrong', newPass: 'new', callback: jest.fn()})(store.dispatch));
        expect(reEncryptKeyBundle).not.toHaveBeenCalled();
        expect(alert.mock.calls.pop()![0]).toBe('Incorrect password');

        [reEncryptKeyBundle, reEncryptCiphers, createNewPasswordHash, commit, abandon].forEach((spy) => spy.mockRestore());
    });

    test('logout()', async () => {
        globalData.unsubscribeNotifications = jest.fn();
        await AsyncStorage.setItem('@userId', 'userId');
        await AsyncStorage.setItem('@loggedIn', 'loggedIn');
        const initialState = store.getState();
        expect(initialState.auth.finishedRegistration).toBe(true);

        const func = auth.logout({callback: jest.fn()});
        await waitFor(() => func(store.dispatch));

        const updatedState = store.getState();
        expect(updatedState.auth).toStrictEqual(authInitialState);
        expect(updatedState.imagesIds).toStrictEqual({});
        expect(updatedState.images).toStrictEqual({});
        expect(updatedState.messages).toStrictEqual({});
        expect(updatedState.groups).toStrictEqual({});
        expect(updatedState.connections).toStrictEqual({});
        expect(updatedState.fetched).toStrictEqual(fetchedInitialState);
        expect(updatedState.app).toStrictEqual(appInitialState);
        expect(updatedState.appTemp).toStrictEqual(appTempInitialState);
        const userId = await AsyncStorage.getItem('@userId');
        const loggedIn = await AsyncStorage.getItem('@loggedIn');
        expect(userId).toBeNull();
        expect(loggedIn).toBeNull();
    });

    test('checkUsername()', async () => {
        const initialState = store.getState();
        expect(initialState.appTemp.validUsername).toStrictEqual({});

        const func = auth.checkUsername({username: 'username'});
        await waitFor(() => func(store.dispatch));

        const updatedState = store.getState();
        expect(updatedState.appTemp.validUsername).toStrictEqual({username: 'username', valid: true});
        expect(updatedState.appTemp.searching).toBe(false);
    });

    test('fetchDevices()', async () => {
        expect(store.getState().appTemp.devices).not.toStrictEqual([{id: 'deviceA'}]);

        const func = auth.fetchDevices({callback: jest.fn()});
        await waitFor(() => func(store.dispatch));

        expect(store.getState().appTemp.devices).toStrictEqual([{id: 'deviceA'}]);
    });

    test('fetchUserDevices()', async () => {
        expect(store.getState().appTemp.devices).not.toStrictEqual([{id: 'deviceA'}]);

        const func = auth.fetchUserDevices(jest.fn());
        await waitFor(() => func(store.dispatch));

        expect(store.getState().appTemp.devices).toStrictEqual([{id: 'deviceA'}]);
    });

    test('updateChatDevice()', async () => {
        expect(store.getState().app.chatDeviceId).not.toBe('newDeviceId');

        const func = auth.updateChatDevice('newDeviceId', false);
        await waitFor(() => func(store.dispatch));

        expect(store.getState().app.preferences.chatDeviceId).toBe('newDeviceId');
    });

    test('cancelRegistration()', async () => {
        const config = configureStore({
            ...state,
            appTemp: {...state.appTemp, country: {code: 'US', dialCode: '+1', name: 'United States'}},
        });
        store = config.store;
        await AsyncStorage.setItem('@userId', 'userId');
        await AsyncStorage.setItem('@loggedIn', '1');

        const func = auth.cancelRegistration({callback: jest.fn()});
        await waitFor(() => func(store.dispatch));

        const userId = await AsyncStorage.getItem('@userId');
        const loggedIn = await AsyncStorage.getItem('@loggedIn');
        expect(userId).toBeNull();
        expect(loggedIn).toBeNull();
        expect(store.getState().appTemp).toStrictEqual(appTempInitialState);
    });

    test('recreateUser()', async () => {
        const config = configureStore({...state, auth: authInitialState, groups: {}});
        store = config.store;
        await AsyncStorage.setItem('@userId', 'oldUserId');

        const func = auth.recreateUser({callback: jest.fn()});
        await waitFor(() => func(store.dispatch));

        const updatedState = store.getState();
        const userId = await AsyncStorage.getItem('@userId');
        expect(updatedState.auth.user.id).toBe('newUserId');
        expect(updatedState.groups.groupX).toBeTruthy();
        expect(userId).toBe('newUserId');
    });
});
