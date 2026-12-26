import React, {useCallback, useEffect, useState} from 'react';
import {ActivityIndicator, Alert, StyleSheet, Switch, TouchableOpacity, View} from 'react-native';
import {RouteProp} from '@react-navigation/native';
import {Text} from '@/src/components';
import StickProtocol from '@/modules/stick-protocol';
import {stickProtocolHandlers as SPH} from '@/src/actions/SPHandlers';
import type {CommonStackParamList} from '@/src/navigators/types';

interface SafetyNumberScreenProps {
    route: RouteProp<CommonStackParamList, 'SafetyNumber'>;
}

type Codes = {
    /** The code for the key this device trusts; null when the contact is not pinned yet. */
    current: string | null;
    /** The code for the key the server presents now, when it is not the trusted one (an identity change). */
    candidate: string | null;
};

/**
 * The security code of a contact: 60 digits derived from this account's root identity key and the contact's, the
 * same on both devices and unchanged by key rotations, so one comparison out of band covers the whole relationship.
 * After an identity change the code of the key being presented is shown beside the trusted one, so the user
 * compares the new code with the contact before accepting it. The user can mark the contact as verified.
 */
const SafetyNumberScreen: React.FC<SafetyNumberScreenProps> = ({route}) => {
    const {user} = route.params;
    const [codes, setCodes] = useState<Codes | undefined>(undefined);
    const [verified, setVerified] = useState(false);

    const load = useCallback(async () => {
        try {
            const [ownChain, theirChain, trusted] = await Promise.all([
                SPH.fetchIdentityKeyChain(SPH.userId),
                SPH.fetchIdentityKeyChain(user.id),
                StickProtocol.trustedIdentity(user.id).catch(() => null),
            ]);
            const current = ownChain.length ? await StickProtocol.safetyNumber(ownChain, user.id) : null;
            // The chain the server serves now starts at the contact's current root; when it is not the trusted
            // root, its code is the one to compare before accepting.
            const servedRoot = theirChain.length ? theirChain[0].public : null;
            const candidate =
                ownChain.length && servedRoot && servedRoot !== trusted?.root
                    ? await StickProtocol.safetyNumber(ownChain, user.id, servedRoot)
                    : null;
            setCodes({current, candidate});
            setVerified(!!trusted?.verified);
        } catch (error) {
            setCodes({current: null, candidate: null});
        }
    }, [user.id]);

    useEffect(() => {
        load();
    }, [load]);

    const toggleVerified = async (value: boolean) => {
        setVerified(value);
        await StickProtocol.setIdentityVerified(user.id, value);
    };

    const accept = async () => {
        try {
            const accepted = await SPH.acceptIdentity(user.id);
            if (!accepted) throw new Error('not accepted');
            await load();
        } catch (error) {
            Alert.alert('Could not accept', 'The new security code could not be confirmed with the server. Try again later.');
        }
    };

    const firstName = user.name.split(' ')[0];
    const grid = (code: string, testID: string) => (
        <View style={s.grid} testID={testID}>
            {code.match(/.{1,5}/g)!.map((group, index) => (
                <Text key={index} style={s.group}>
                    {group}
                </Text>
            ))}
        </View>
    );
    return (
        <View style={s.container}>
            <Text style={s.intro}>
                To verify that your messages with {firstName} are end-to-end encrypted, compare the code below with
                the one on {firstName}&#39;s device. It changes only when {firstName} starts a new account.
            </Text>
            {codes === undefined && <ActivityIndicator style={{marginTop: 24}} />}
            {codes && !codes.current && !codes.candidate && (
                <Text style={s.unavailable}>
                    The security code is not available yet: exchange a message with {firstName} first.
                </Text>
            )}
            {codes?.candidate && (
                <View>
                    <Text style={s.label}>New security code</Text>
                    <Text style={s.hint}>
                        {firstName}&#39;s security code has changed. Compare this new code with {firstName} before
                        accepting it.
                    </Text>
                    {grid(codes.candidate, 'candidate-safety-number')}
                    <TouchableOpacity onPress={accept} style={s.accept} testID="accept-candidate">
                        <Text style={s.acceptText}>Accept new security code</Text>
                    </TouchableOpacity>
                </View>
            )}
            {codes?.current && (
                <View>
                    {codes.candidate && <Text style={s.label}>Previous security code</Text>}
                    {grid(codes.current, 'safety-number')}
                </View>
            )}
            {codes?.current && !codes.candidate && (
                <View style={s.row}>
                    <Text style={s.rowText}>Mark as verified</Text>
                    <Switch value={verified} onValueChange={toggleVerified} testID="mark-verified" />
                </View>
            )}
        </View>
    );
};

const s = StyleSheet.create({
    container: {flex: 1, padding: 20},
    intro: {fontSize: 15, color: '#333', lineHeight: 22},
    unavailable: {marginTop: 24, color: 'grey', textAlign: 'center'},
    label: {marginTop: 24, fontSize: 13, color: 'grey', textTransform: 'uppercase', letterSpacing: 1},
    hint: {marginTop: 6, fontSize: 14, color: '#333'},
    grid: {
        flexDirection: 'row',
        flexWrap: 'wrap',
        justifyContent: 'center',
        marginTop: 12,
        paddingVertical: 20,
        backgroundColor: '#F4F4FA',
        borderRadius: 12,
    },
    group: {width: '25%', textAlign: 'center', fontSize: 18, fontFamily: 'monospace', marginVertical: 6, letterSpacing: 1},
    accept: {alignSelf: 'center', marginTop: 12},
    acceptText: {color: '#6060FF', fontSize: 16},
    row: {flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', marginTop: 32},
    rowText: {fontSize: 16},
});

export default SafetyNumberScreen;
