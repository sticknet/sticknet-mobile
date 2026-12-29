/**
 * Object and array arguments reach the Android module as JSON text and the iOS module as they are: Expo's Android
 * converter for untyped values refuses a null nested inside an array or object, which the server's bundles contain
 * (a key chain's first entry has no signature). The two platforms are exercised through the wrapper as the app
 * calls it.
 */
const mockNative: Record<string, jest.Mock> = {
    reInitialize: jest.fn(() => Promise.resolve(true)),
    initPairwiseSession: jest.fn(() => Promise.resolve()),
    trustIdentity: jest.fn(() => Promise.resolve('pinned')),
    decryptDSKs: jest.fn(() => Promise.resolve(true)),
    reinitMyStickySession: jest.fn(() => Promise.resolve(true)),
    initialize: jest.fn(),
};

jest.mock('expo', () => ({
    requireNativeModule: () => new Proxy(mockNative, {get: (target: any, name: string) => target[name] ?? jest.fn()}),
    NativeModule: class {},
}));

const bundle = {
    userId: 'u1',
    localId: 7,
    identityKey: 'ik',
    identityKeyChain: [{id: 0, public: 'ik', prevKeyId: null, signature: null, timestamp: 1}],
    senderKeys: [{stickId: 's1', preKeyId: null}],
};

const loadWrapper = (os: 'android' | 'ios') => {
    jest.resetModules();
    jest.doMock('react-native', () => ({Platform: {OS: os}}));
    // eslint-disable-next-line @typescript-eslint/no-require-imports
    return require('./StickProtocolModule').default;
};

afterEach(() => jest.clearAllMocks());

test('Android receives JSON text with the nulls kept, and the other arguments untouched', async () => {
    const wrapper = loadWrapper('android');
    await wrapper.reInitialize(bundle, 'pw', 'u1');
    expect(mockNative.reInitialize).toHaveBeenCalledWith(JSON.stringify(bundle), 'pw', 'u1');
    expect(JSON.parse(mockNative.reInitialize.mock.calls[0][0] as string).identityKeyChain[0].signature).toBeNull();

    await wrapper.initPairwiseSession(bundle);
    expect(mockNative.initPairwiseSession).toHaveBeenCalledWith(JSON.stringify(bundle));

    await wrapper.trustIdentity('u2', bundle.identityKeyChain);
    expect(mockNative.trustIdentity).toHaveBeenCalledWith('u2', JSON.stringify(bundle.identityKeyChain), '[]');
    const prior = [{ id: 1, public: 'K1', timestamp: '1' }];
    await wrapper.trustIdentity('u2', bundle.identityKeyChain, prior);
    expect(mockNative.trustIdentity).toHaveBeenLastCalledWith('u2', JSON.stringify(bundle.identityKeyChain), JSON.stringify(prior));

    await wrapper.decryptDSKs([{senderId: 'u2', stickId: 's1', key: 'k', identityKeyId: 0}]);
    expect(typeof mockNative.decryptDSKs.mock.calls[0][0]).toBe('string');

    await wrapper.reinitMyStickySession('u1', bundle.senderKeys[0]);
    expect(mockNative.reinitMyStickySession).toHaveBeenCalledWith('u1', JSON.stringify(bundle.senderKeys[0]));
});

test('iOS receives the objects themselves', async () => {
    const wrapper = loadWrapper('ios');
    await wrapper.reInitialize(bundle, 'pw', 'u1');
    expect(mockNative.reInitialize).toHaveBeenCalledWith(bundle, 'pw', 'u1');
    await wrapper.initPairwiseSession(bundle);
    expect(mockNative.initPairwiseSession).toHaveBeenCalledWith(bundle);
    await wrapper.trustIdentity('u2', bundle.identityKeyChain);
    expect(mockNative.trustIdentity).toHaveBeenCalledWith('u2', bundle.identityKeyChain, []);
    const prior = [{ id: 1, public: 'K1', timestamp: '1' }];
    await wrapper.trustIdentity('u2', bundle.identityKeyChain, prior);
    expect(mockNative.trustIdentity).toHaveBeenLastCalledWith('u2', bundle.identityKeyChain, prior);
});

test('the wrapper guards stay in place in front of the conversion', () => {
    const wrapper = loadWrapper('android');
    expect(wrapper.reinitMyStickySession('', bundle.senderKeys[0])).toBeNull();
    expect(mockNative.reinitMyStickySession).not.toHaveBeenCalled();
});
