import notifee from '@notifee/react-native';

let channelId: string = '';

export async function initNotifications() {
  // Request permissions (required for iOS)
  await notifee.requestPermission();

  // Create a channel (required for Android)
  channelId = await notifee.createChannel({
    id: 'default',
    name: 'Default Channel',
  });
}

/// Pass the Pushed messageId as [id]. When the same message also arrives over APNs the
/// SDK removes the already shown copy by that identifier — without it the user sees the
/// notification twice, once from here and once from the system.
export async function displayNotification(
  title: string,
  body: string,
  id?: string
) {
  await notifee.displayNotification({
    ...(id ? { id } : {}),
    title: title,
    body: body,
    android: {
      channelId,
    },
  });
}
