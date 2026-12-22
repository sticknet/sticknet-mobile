import React, {useEffect, useRef, useState} from 'react';
import {
    FlatList,
    Keyboard,
    KeyboardAvoidingView,
    NativeScrollEvent,
    Platform,
    SafeAreaView,
    StyleSheet,
    TouchableOpacity,
    View,
} from 'react-native';
import {connect, ConnectedProps} from 'react-redux';
import type {NavigationProp, RouteProp} from '@react-navigation/native';
import {Composer, Icon, Post, RepliedModal, Text} from '@/src/components';
import {globalData} from '@/src/actions/globalVariables';
import {app, groups, stickRoom} from '@/src/actions';
import {isCloseToBottom} from '@/src/utils';
import MessageModal from '@/src/components/Modals/MessageModal';
import ReactionsModal from '@/src/components/Modals/ReactionsModal';
import PendingModal from '@/src/components/Modals/PendingModal';
import type {IApplicationState, TGroup, TMessage, TUser} from '@/src/types';
import type {ChatStackParamList} from '@/src/navigators/types';
import colors from '@/src/foundations/colors';

let isActive = true;

interface StickRoomScreenProps {
    route: RouteProp<ChatStackParamList, 'StickRoom'>;
    navigation: NavigationProp<ChatStackParamList>;
}

type ReduxProps = ConnectedProps<typeof connector>;

type Props = StickRoomScreenProps & ReduxProps;

const StickRoomScreen: React.FC<Props> = (props) => {
    const params = props.route.params;
    const listRef = useRef<FlatList<TMessage>>(null);
    // KeyboardAvoidingView measures itself relative to its parent, so it must be told how much sits above
    // it (status bar, native header, top tab bar). Measure that instead of guessing: the values differ per
    // device and navigator, and a short offset leaves the composer under the keyboard.
    const containerRef = useRef<React.ComponentRef<typeof View>>(null);
    const [keyboardOffset, setKeyboardOffset] = useState(0);
    const measureKeyboardOffset = () => {
        if (Platform.OS !== 'ios') return;
        containerRef.current?.measureInWindow((_x: number, y: number) => {
            if (Number.isFinite(y) && y >= 0) setKeyboardOffset(y);
        });
    };

    const didMount = async () => {
        if (params.isGroup && !props.fetchedGroupMembers) {
            await props.fetchGroupMembers({group: props.target as TGroup});
        } else {
            await props.connectOneToOne({target: props.target, user: props.user});
        }
        await props.connect({target: props.target, user: props.user});
        if (props.removedRoom) {
            props.fetchMessagesSingleTarget({target: props.target, user: props.user});
        }
    };

    const [keyboardHeight, setKeyboardHeight] = useState(0);

    useEffect(() => {
        didMount();
        return () => {
            globalData.hideTabBar = false;
            props.disconnect({roomId: props.target.roomId, userId: props.user.id});
        };
    }, []);

    useEffect(() => {
        if (props.appState !== 'active' && isActive) {
            props.disconnect({roomId: props.target.roomId, userId: props.user.id});
            isActive = false;
        } else if (props.appState === 'active' && !isActive) {
            props.connect({target: props.target, user: props.user});
            isActive = true;
        }
    }, [props.appState]);

    useEffect(() => {
        const showSub = Keyboard.addListener('keyboardDidShow', (e) => {
            setKeyboardHeight(e.endCoordinates.height);
            // Scroll to bottom when keyboard appears
            listRef.current?.scrollToOffset({offset: 0, animated: true});
        });
        const hideSub = Keyboard.addListener('keyboardDidHide', () => {
            setKeyboardHeight(0);
        });

        return () => {
            showSub.remove();
            hideSub.remove();
        };
    }, []);

    const renderItem = ({item, index}: {item: TMessage; index: number}) => (
        <Post
            roomId={props.target.roomId}
            messageId={item.id}
            prevMessageId={Object.values(props.messages)[index + 1]?.id}
            testID={`message-${index}`}
        />
    );

    let loadingMore = false;

    const onScroll = (e: {nativeEvent: NativeScrollEvent}) => {
        if (e.nativeEvent.contentOffset.y > 100 && isCloseToBottom(e, 50) && !loadingMore) {
            loadingMore = true;
            props.fetchOlderMessages({target: props.target, user: props.user, callback: () => (loadingMore = false)});
        }
    };

    const onEndReached = () => {
        if (!loadingMore && Object.keys(props.messages).length >= 20) {
            loadingMore = true;
            props.fetchOlderMessages({target: props.target, user: props.user, callback: () => (loadingMore = false)});
        }
    };

    const footer = () => {
        const list = [
            [
                {text: 'End-to-end encrypted', icon: 'circle-check'},
                {text: 'Multi Device', icon: 'circle-check'},
                {text: 'Full Resolution Media', icon: 'circle-check'},
            ],
            [
                {text: 'Decentralized storage', icon: 'circle-check'},
                {text: 'Persistent History', icon: 'circle-check'},
                {text: 'Organized Albums', icon: 'circle-check'},
            ],
        ];
        return (
            <View style={s.infoContainer}>
                {list.map((arr) => (
                    <View style={{paddingHorizontal: 12}} key={arr[0].text}>
                        {arr.map((item, index) => (
                            <View style={s.infoItem} key={item.text + index.toString()}>
                                <Icon name={item.icon} solid color="darkgrey" space />
                                <Text style={s.infoText}>{item.text}</Text>
                            </View>
                        ))}
                    </View>
                ))}
            </View>
        );
    };

    const memberRequests = () => {
        const {requestsCount, admins} = props.target as TGroup;
        if (!(requestsCount > 0 && admins.includes(props.user.id))) return null;
        return (
            <TouchableOpacity
                style={s.requestsContainer}
                activeOpacity={1}
                onPress={() =>
                    props.navigation.navigate({
                        name: 'MemberRequests',
                        params: {
                            id: props.target.id,
                            requestsCount,
                        },
                        merge: true,
                    })
                }
            >
                <Text style={s.requests}>
                    {requestsCount} Pending Member Request{requestsCount > 1 && 's'}
                </Text>
            </TouchableOpacity>
        );
    };
    return (
        <View style={{flex: 1, backgroundColor: colors.lightWhite}} ref={containerRef} onLayout={measureKeyboardOffset}>
            <KeyboardAvoidingView
                style={{flex: 1, backgroundColor: colors.lightWhite}}
                behavior={Platform.OS === 'ios' ? 'padding' : undefined}
                keyboardVerticalOffset={Platform.OS === 'ios' ? keyboardOffset : 0}
            >
                <SafeAreaView style={{flex: 1, backgroundColor: colors.lightWhite}}>
                    {memberRequests()}
                    <FlatList
                        ref={listRef}
                        data={Object.values(props.messages)}
                        renderItem={renderItem}
                        keyExtractor={(message) => message.id}
                        inverted
                        initialNumToRender={25}
                        contentContainerStyle={{paddingTop: 24, flexGrow: 1}}
                        style={{flex: 1}}
                        onScroll={onScroll}
                        onEndReached={onEndReached}
                        ListFooterComponent={footer}
                        ListFooterComponentStyle={{flex: 1, justifyContent: 'flex-start'}}
                    />
                    <View style={[s.toolbar, {paddingBottom: Platform.OS === 'android' ? keyboardHeight : 0}]}>
                        <Composer target={props.target} />
                    </View>
                    <MessageModal />
                    <ReactionsModal />
                    <RepliedModal />
                    <PendingModal
                        isVisible={!!props.pendingModal}
                        hideModal={() => props.dispatchAppTempProperty({pendingModal: null})}
                        // @ts-ignore
                        name={props.pendingModal?.nameOfUser}
                    />
                </SafeAreaView>
            </KeyboardAvoidingView>
        </View>
    );
};

const s = StyleSheet.create({
    toolbar: {
        paddingVertical: 8,
        // height: 120
    },
    infoContainer: {
        paddingBottom: 12,
        alignSelf: 'center',
        flexDirection: 'row',
    },
    infoItem: {
        flexDirection: 'row',
        marginTop: 12,
        alignItems: 'center',
    },
    infoText: {
        color: 'darkgrey',
        fontSize: 13,
    },
    requestsContainer: {
        backgroundColor: '#6060FF',
        padding: 4,
        borderTopColor: '#fff',
        borderTopWidth: StyleSheet.hairlineWidth,
    },
    requests: {
        fontSize: 15,
        color: '#ffffff',
        textAlign: 'center',
    },
});

const mapStateToProps = (state: IApplicationState, ownProps: StickRoomScreenProps) => {
    const {roomId, isGroup, id} = ownProps.route.params;
    return {
        target:
            id === state.auth.user!.id
                ? state.auth.user!
                : isGroup
                ? state.groups[id]
                : state.connections[id] || state.users[id],
        user: state.auth.user as TUser,
        messages: state.messages[roomId] || {},
        appState: state.appState,
        fetchedGroupMembers: state.fetched.members[id],
        removedRoom: state.removedRooms[roomId],
        pendingModal: state.appTemp.pendingModal,
    };
};

const connector = connect(mapStateToProps, {...groups, ...stickRoom, ...app});

export default connector(StickRoomScreen);
