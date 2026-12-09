import { useState, useEffect } from 'react';
import {
  StyleSheet,
  View,
  Text,
  TouchableOpacity,
  Image,
  Clipboard,
  Alert,
  StatusBar,
  NativeEventEmitter,
  NativeModules,
  Platform,
} from 'react-native';
import {
  startService,
  resetToken,
  enableVoip,
  endCall,
  PushedEventTypes,
  setUseNativeNotifications,
} from '@PushedLab/pushed-react-native';
import { initNotifications, displayNotification } from './Notifee';

export default function App() {
  const [token, setToken] = useState('');
  const [isLoading, setIsLoading] = useState(true);
  const [serviceActive, setServiceActive] = useState(false);
  const [voipToken, setVoipToken] = useState('');
  const [callState, setCallState] = useState('');

  useEffect(() => {
    initNotifications();

    // На Android уведомление рисует нативный SDK — так работает переход по
    // pushedNotification.url при нажатии. Должно стоять ДО startService.
    setUseNativeNotifications(Platform.OS === 'android');

    // Автоматически запускаем сервис при загрузке приложения
    console.log('Auto-starting Pushed Service');
    startService('', '').then((newToken: string) => {
      console.log(`Service has started: ${newToken}`);
      setToken(newToken);
      setServiceActive(true);
      setIsLoading(false);
    }).catch((error: any) => {
      console.error('Failed to start service:', error);
      setIsLoading(false);
    });

    const eventEmitter = new NativeEventEmitter(
      NativeModules.PushedReactNative
    );

    function extractTitleBody(input: any): { title: string; body: string } {
      try {
        // Native emits { message: string }, but allow direct object/string too
        const raw = typeof input === 'string' ? input : (input?.message ?? input);
        const parsed = typeof raw === 'string' ? JSON.parse(raw) : raw;

        // 1) pushedNotification format
        const pn = parsed?.pushedNotification;
        if (pn && (pn.Title || pn.Body)) {
          return {
            title: pn.Title ?? '',
            body: pn.Body ?? '',
          };
        }

        // 2) APNs aps.alert format
        const aps = parsed?.aps;
        if (aps?.alert) {
          if (typeof aps.alert === 'string') {
            return { title: '', body: aps.alert };
          }
          return {
            title: aps.alert.title ?? '',
            body: aps.alert.body ?? '',
          };
        }

        // 3) Flat title/body
        if (parsed?.title || parsed?.body) {
          return { title: parsed.title ?? '', body: parsed.body ?? '' };
        }

        // 4) Fallback to data/message
        const bodyStr =
          typeof parsed?.data === 'string'
            ? parsed.data
            : parsed?.message ?? JSON.stringify(parsed ?? input);
        return { title: 'Новое сообщение', body: bodyStr };
      } catch (e) {
        // Non‑JSON payload – show as text
        const text = typeof input === 'string' ? input : JSON.stringify(input);
        return { title: 'Новое сообщение', body: text };
      }
    }

    const eventListener = eventEmitter.addListener(
      PushedEventTypes.PUSH_RECEIVED,
      (payload: any) => {
        console.log('PUSH_RECEIVED payload:', payload);
        if (Platform.OS === 'android') return; // баннер уже показал нативный SDK
        // В фоне при включённом APNs баннер рисует сам iOS — свой показывать нельзя.
        if (payload?.shouldDisplay === false) {
          console.log('PUSH_RECEIVED: skipping display, APNs draws it');
          return;
        }
        const { title, body } = extractTitleBody(payload);
        // Passed to Notifee as the notification id so the SDK can remove this copy
        // when the same message also arrives over APNs.
        let messageId: string | undefined;
        try {
          messageId = JSON.parse(payload.message)?.messageId;
        } catch (e) {
          console.warn('PUSH_RECEIVED: payload.message is not JSON');
        }
        displayNotification(title, body, messageId);
      }
    );

    // VoIP. Системный экран звонка рисует CallKit внутри SDK — здесь только события.
    if (Platform.OS === 'ios') {
      enableVoip('Pushed Demo')
        .then((t: string | null) => {
          console.log('enableVoip -> voipToken:', t);
          if (t) setVoipToken(t);
        })
        .catch((e: any) => console.warn('enableVoip failed:', e));
    }

    const voipTokenListener = eventEmitter.addListener(
      PushedEventTypes.VOIP_TOKEN_UPDATED,
      (payload: any) => {
        console.log('VOIP_TOKEN_UPDATED:', payload);
        if (payload?.voipToken) setVoipToken(payload.voipToken);
      }
    );

    const callIncoming = eventEmitter.addListener(
      PushedEventTypes.CALL_INCOMING,
      (call: any) => {
        console.log('CALL_INCOMING:', call);
        setCallState(`входящий: ${call?.displayName ?? '—'}`);
      }
    );

    const callAnswered = eventEmitter.addListener(
      PushedEventTypes.CALL_ANSWERED,
      (call: any) => {
        console.log('CALL_ANSWERED:', call);
        setCallState(`принят: ${call?.displayName ?? '—'}`);
        // Здесь заказчик поднимает SIP-сессию. В демке просто закрываем экран
        // звонка через 5 секунд, иначе он останется висеть.
        if (call?.callId) setTimeout(() => endCall(call.callId), 5000);
      }
    );

    const callDeclined = eventEmitter.addListener(
      PushedEventTypes.CALL_DECLINED,
      (call: any) => {
        console.log('CALL_DECLINED:', call);
        setCallState(`сброшен: ${call?.displayName ?? '—'}`);
      }
    );

    // На первом холодном запуске токен может быть ещё не готов в момент
    // резолва startService() — приходит отдельным событием, когда готов.
    const tokenListener = eventEmitter.addListener(
      PushedEventTypes.TOKEN_UPDATED,
      (payload: any) => {
        if (payload?.token) {
          console.log('TOKEN_UPDATED payload:', payload);
          setToken(payload.token);
          setServiceActive(true);
          setIsLoading(false);
        }
      }
    );

    return () => {
      eventListener.remove();
      tokenListener.remove();
      voipTokenListener.remove();
      callIncoming.remove();
      callAnswered.remove();
      callDeclined.remove();
    };
  }, []);

  // Drops the stored token and registers a new one. The old token stays owned by
  // whichever Pushed application published into it first, so only a fresh one helps.
  const onResetToken = async () => {
    try {
      setToken('');
      const cleared = await resetToken();
      console.log('resetToken ->', cleared);
      const newToken = await startService('', '');
      console.log('token after reset:', newToken);
      // startService resolves with whatever is stored; the freshly issued token can
      // arrive a moment later, and TOKEN_UPDATED below picks that up.
      if (newToken) setToken(newToken);
    } catch (e) {
      console.warn('resetToken failed:', e);
    }
  };

  const copyToClipboard = () => {
    Clipboard.setString(token);
    Alert.alert('Copied!', 'Token copied to clipboard');
  };

  return (
    <View style={styles.container}>
      <StatusBar barStyle="light-content" backgroundColor="#1a1a1a" />
      
      {/* Логотип PUSHED */}
      <View style={styles.logoContainer}>
        <Image 
          source={require('../assets/pushed_logo.png')} 
          style={styles.logo}
          resizeMode="contain"
        />
      </View>

      {/* Service status */}
      <View style={styles.section}>
        <Text style={styles.sectionTitle}>Service status</Text>
        <Text style={[styles.statusText, serviceActive ? styles.activeStatus : styles.inactiveStatus]}>
          {isLoading ? 'Loading...' : serviceActive ? 'Active' : 'Service not active'}
        </Text>
      </View>

      {/* VoIP */}
      {Platform.OS === 'ios' && (
        <View style={styles.section}>
          <Text style={styles.sectionTitle}>VoIP</Text>
          <Text style={styles.tokenText} numberOfLines={2} ellipsizeMode="middle">
            {voipToken || 'нет voip-токена'}
          </Text>
          {callState ? <Text style={styles.statusText}>{callState}</Text> : null}
        </View>
      )}

      {/* Client token */}
      <View style={styles.section}>
        <Text style={styles.sectionTitle}>Client token</Text>
        <Text style={styles.tokenText} numberOfLines={2} ellipsizeMode="middle">
          {token || 'No token available'}
        </Text>
        
        {token && (
          <TouchableOpacity style={styles.copyButton} onPress={copyToClipboard}>
            <View style={styles.copyIconContainer}>
              <Text style={styles.copyIcon}>📋</Text>
            </View>
            <Text style={styles.copyButtonText}>Copy token</Text>
          </TouchableOpacity>
        )}

        <TouchableOpacity style={styles.copyButton} onPress={onResetToken}>
          <View style={styles.copyIconContainer}>
            <Text style={styles.copyIcon}>🔄</Text>
          </View>
          <Text style={styles.copyButtonText}>Reset token</Text>
        </TouchableOpacity>
      </View>
    </View>
  );
}

const styles = StyleSheet.create({
  container: {
    flex: 1,
    backgroundColor: '#1a1a1a',
    paddingHorizontal: 20,
    paddingTop: 60,
  },
  logoContainer: {
    alignItems: 'center',
    marginBottom: 60,
  },
  logo: {
    width: 200,
    height: 60,
  },
  section: {
    marginBottom: 40,
  },
  sectionTitle: {
    fontSize: 24,
    fontWeight: '600',
    color: '#ffffff',
    textAlign: 'center',
    marginBottom: 10,
  },
  statusText: {
    fontSize: 18,
    textAlign: 'center',
    fontWeight: '500',
  },
  activeStatus: {
    color: '#4CAF50',
  },
  inactiveStatus: {
    color: '#F44336',
  },
  tokenText: {
    fontSize: 14,
    color: '#ffffff',
    textAlign: 'center',
    marginBottom: 20,
    paddingHorizontal: 10,
    lineHeight: 20,
  },
  copyButton: {
    flexDirection: 'row',
    alignItems: 'center',
    justifyContent: 'center',
    backgroundColor: '#2a2a2a',
    paddingVertical: 15,
    paddingHorizontal: 20,
    borderRadius: 12,
    marginHorizontal: 20,
  },
  copyIconContainer: {
    marginRight: 10,
  },
  copyIcon: {
    fontSize: 16,
  },
  copyButtonText: {
    color: '#ffffff',
    fontSize: 16,
    fontWeight: '500',
  },
});
