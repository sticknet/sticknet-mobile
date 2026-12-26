import React, {useEffect, useState} from 'react';
import {ActivityIndicator, StyleSheet, Switch, View} from 'react-native';
import {RouteProp} from '@react-navigation/native';
import {Text} from '@/src/components';
import StickProtocol from '@/modules/stick-protocol';
import {stickProtocolHandlers as SPH} from '@/src/actions/SPHandlers';
import type {CommonStackParamList} from '@/src/navigators/types';

interface SafetyNumberScreenProps {
    route: RouteProp<CommonStackParamList, 'SafetyNumber'>;
}

/**
 * The security code of a contact: 60 digits derived from this account's root identity key and the contact's, the
 * same on both devices and unchanged by key rotations, so one comparison out of band covers the whole relationship.
 * The user can mark the contact as verified after comparing.
 */
const SafetyNumberScreen: React.FC<SafetyNumberScreenProps> = ({route}) => {
    const {user} = route.params;
    const [number, setNumber] = useState<string | null | undefined>(undefined);
    const [verified, setVerified] = useState(false);

    useEffect(() => {
        let cancelled = false;
        (async () => {
            const [code, trusted] = await Promise.all([
                SPH.safetyNumber(user.id).catch(() => null),
                StickProtocol.trustedIdentity(user.id).catch(() => null),
            ]);
            if (cancelled) return;
            setNumber(code);
            setVerified(!!trusted?.verified);
        })();
        return () => {
            cancelled = true;
        };
    }, [user.id]);

    const toggleVerified = async (value: boolean) => {
        setVerified(value);
        await StickProtocol.setIdentityVerified(user.id, value);
    };

    const firstName = user.name.split(' ')[0];
    return (
        <View style={s.container}>
            <Text style={s.intro}>
                To verify that your messages with {firstName} are end-to-end encrypted, compare the code below with
                the one on {firstName}&#39;s device. It changes only when {firstName} starts a new account.
            </Text>
            {number === undefined && <ActivityIndicator style={{marginTop: 24}} />}
            {number === null && (
                <Text style={s.unavailable}>
                    The security code is not available yet: exchange a message with {firstName} first.
                </Text>
            )}
            {number && (
                <View style={s.grid} testID="safety-number">
                    {number.match(/.{1,5}/g)!.map((group, index) => (
                        <Text key={index} style={s.group}>
                            {group}
                        </Text>
                    ))}
                </View>
            )}
            {number && (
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
    grid: {
        flexDirection: 'row',
        flexWrap: 'wrap',
        justifyContent: 'center',
        marginTop: 28,
        paddingVertical: 20,
        backgroundColor: '#F4F4FA',
        borderRadius: 12,
    },
    group: {width: '25%', textAlign: 'center', fontSize: 18, fontFamily: 'monospace', marginVertical: 6, letterSpacing: 1},
    row: {flexDirection: 'row', alignItems: 'center', justifyContent: 'space-between', marginTop: 32},
    rowText: {fontSize: 16},
});

export default SafetyNumberScreen;
