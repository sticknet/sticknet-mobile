import React from 'react';
import {Alert, StyleSheet, Text, TouchableOpacity, View} from 'react-native';
import {widthPercentageToDP as w} from 'react-native-responsive-screen';
import {connect, ConnectedProps} from 'react-redux';
import KeyIcon from '@sticknet/react-native-vector-icons/AntDesign';
import Button from '@/src/components/Buttons/Button';
import BottomModal from './BottomModal';
import NavigationService from '@/src/actions/NavigationService';
import {stickProtocolHandlers as SPH} from '@/src/actions/SPHandlers';
import {globalData} from '@/src/actions/globalVariables';
import {appTemp} from '@/src/actions/actionTypes';
import type {IApplicationState, TUser} from '@/src/types';

/**
 * Shown when a contact's identity key changed without a valid chain from the key this device trusts (a reinstall,
 * a device on an older release, or an attack), or presented an unverifiable chain. The user can compare the
 * security code with the contact, accept the new key as the contact's, or decide later; in identity mode
 * `enforce` nothing is sent to the contact until the key is accepted.
 */
type ReduxProps = ConnectedProps<typeof connector>;

const IdentityChangeModal: React.FC<ReduxProps> = ({identityChange, connections, users, dismiss}) => {
    if (!identityChange) return null;
    const {userId, status, others} = identityChange;
    const user: TUser | undefined = connections[userId] || users[userId];
    const name = user?.name || 'This contact';
    const first =
        status === 'invalid'
            ? `${name}'s security information could not be verified. Their security code may have changed.`
            : `${name}'s security code has changed. This happens when ${name} reinstalls Sticknet or gets a new device, but it can also mean someone is trying to intercept your messages.`;
    const rest =
        others.length === 0
            ? ''
            : ` The security code of ${
                  others.length === 1 ? 'one other contact' : `${others.length} other contacts`
              } changed as well; each one can be checked from their profile.`;
    const text = first + rest;
    // Dismissed, verified or accepted: no further modal this session (HomeScreen utils keeps the record).
    const close = () => {
        if (globalData.identityChangeReport) globalData.identityChangeReport.dismissed = true;
        dismiss();
    };
    const verify = () => {
        close();
        if (user) NavigationService.navigate('SafetyNumber', {user});
    };
    const accept = async () => {
        try {
            const accepted = await SPH.acceptIdentity(userId);
            if (!accepted) Alert.alert('Could not accept', 'The new security code could not be confirmed with the server. Try again later.');
        } catch (error) {
            Alert.alert('Could not accept', 'The new security code could not be confirmed with the server. Try again later.');
        }
        close();
    };
    return (
        <BottomModal isVisible style={s.modalContainer}>
            <View style={s.modal} testID="identity-change-modal">
                <View style={s.circle}>
                    <KeyIcon name="key" size={40} color="#6060FF" />
                </View>
                <Text style={s.title}>Security code changed</Text>
                <Text style={s.text}>{text}</Text>
                <Button text="Verify security code" onPress={verify} style={{width: w('85%')}} />
                <TouchableOpacity onPress={accept} style={s.secondary} testID="accept-identity">
                    <Text style={s.secondaryText}>Accept new security code</Text>
                </TouchableOpacity>
                <Text onPress={close} style={s.later} testID="dismiss-identity">
                    Not now
                </Text>
            </View>
        </BottomModal>
    );
};

const s = StyleSheet.create({
    modalContainer: {justifyContent: 'flex-end', margin: 0},
    modal: {
        backgroundColor: '#fff',
        borderTopLeftRadius: 20,
        borderTopRightRadius: 20,
        padding: 24,
        alignItems: 'center',
    },
    circle: {
        width: 72,
        height: 72,
        borderRadius: 36,
        backgroundColor: '#EEEEFF',
        alignItems: 'center',
        justifyContent: 'center',
        marginBottom: 12,
    },
    title: {fontSize: 20, fontWeight: 'bold', marginBottom: 12},
    text: {fontSize: 15, textAlign: 'center', color: '#333', marginBottom: 20},
    secondary: {marginTop: 12},
    secondaryText: {color: '#6060FF', fontSize: 16},
    later: {marginTop: 16, color: 'grey', fontSize: 15},
});

const mapStateToProps = (state: IApplicationState) => ({
    identityChange: state.appTemp.identityChange,
    connections: state.connections,
    users: state.users,
});

const connector = connect(mapStateToProps, {
    dismiss: () => ({type: appTemp.DISPATCH_APPTEMP_PROPERTY, payload: {identityChange: null}}),
});

export default connector(IdentityChangeModal);
