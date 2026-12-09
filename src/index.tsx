import { NativeModules, Platform } from 'react-native';

const LINKING_ERROR =
  `The package 'pushed-react-native' doesn't seem to be linked. Make sure: \n\n` +
  Platform.select({ ios: "- You have run 'pod install'\n", default: '' }) +
  '- You rebuilt the app after installing the package\n' +
  '- You are not using Expo Go\n';

const PushedReactNative = NativeModules.PushedReactNative
  ? NativeModules.PushedReactNative
  : new Proxy(
      {},
      {
        get() {
          throw new Error(LINKING_ERROR);
        },
      }
    );

export function startService(serviceName: string, applicationId: string = ''): Promise<string> {
  return PushedReactNative.startService(serviceName, applicationId);
}

export function stopService(): Promise<string> {
  return PushedReactNative.stopService();
}

/// Drops the stored client token. Call startService afterwards to get a new one.
/// iOS only for now.
export function resetToken(): Promise<boolean> {
  if (Platform.OS !== 'ios') return Promise.resolve(false);
  return PushedReactNative.resetToken();
}

// Функция для автоматической инициализации сервиса
export function initializePushedService(): Promise<string> {
  return startService('PushedService');
}

/// Payload of a PUSH_RECEIVED event.
/// `shouldDisplay` is false when the platform already draws the banner itself — schedule
/// your own notification only when it is true, otherwise the user sees two. iOS only;
/// on Android the native SDK draws the banner.
export type PushedMessageEvent = {
  message: string;
  shouldDisplay?: boolean;
};

export enum PushedEventTypes {
  PUSH_RECEIVED = 'PUSH_RECEIVED',
  TOKEN_UPDATED = 'TOKEN_UPDATED',
  VOIP_TOKEN_UPDATED = 'VOIP_TOKEN_UPDATED',
  CALL_INCOMING = 'CALL_INCOMING',
  CALL_ANSWERED = 'CALL_ANSWERED',
  CALL_DECLINED = 'CALL_DECLINED',
}

/// Payload of the CALL_* events. `payload` is the raw JSON the backend sent in the
/// voip push, if it was encodable.
export type PushedCallEvent = {
  callId: string;
  displayName: string;
  payload?: string;
};

/// Turns on VoIP pushes: PushKit registers a separate token and CallKit shows the system
/// call screen before the app is even awake. iOS only.
///
/// Requires a VoIP Services Certificate for the bundle id, the `voip` value in
/// UIBackgroundModes and the Push Notifications capability. Resolves with the current
/// PushKit token, which may be null until iOS issues one.
///
/// `callerName` is the label on the call screen.
///
/// Resolves with null on a first launch — PushKit issues the token asynchronously. Listen
/// for VOIP_TOKEN_UPDATED to get it when it arrives.
export function enableVoip(callerName: string = 'Pushed'): Promise<string | null> {
  if (Platform.OS !== 'ios') return Promise.resolve(null);
  return PushedReactNative.enableVoip(callerName);
}

export function disableVoip(): Promise<void> {
  if (Platform.OS !== 'ios') return Promise.resolve();
  return PushedReactNative.disableVoip();
}

/// Dismisses the system call screen — the other side hung up, or the call failed to start.
export function endCall(callId: string): Promise<void> {
  if (Platform.OS !== 'ios') return Promise.resolve();
  return PushedReactNative.endCall(callId);
}

export class Push {
  [key: string]: any;

  constructor(data: { [key: string]: any }) {
    Object.assign(this, data);
  }
}

// Позволяет задать applicationId до запуска сервиса
export function setApplicationId(applicationId: string): void {
  PushedReactNative.setApplicationId(applicationId);
}

// Android only. Call before startService to let the SDK draw notifications and open url on tap.
// iOS handles the tap natively regardless.
export function setUseNativeNotifications(enabled: boolean): void {
  if (Platform.OS !== 'android') return;
  PushedReactNative.setUseNativeNotifications(enabled);
}
