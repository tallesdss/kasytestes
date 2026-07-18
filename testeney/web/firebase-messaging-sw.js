importScripts('https://www.gstatic.com/firebasejs/10.7.0/firebase-app-compat.js');
importScripts('https://www.gstatic.com/firebasejs/10.7.0/firebase-messaging-compat.js');

firebase.initializeApp({
  apiKey: 'AIzaSyA4xpd2RcmQQjfmqqVMfem4oagDB6hKVFo',
  appId: '1:1099028708792:web:e1029fc6c6da0280d9e34d',
  messagingSenderId: '1099028708792',
  projectId: 'testeney-pp49bm',
  authDomain: 'testeney-pp49bm.firebaseapp.com',
  storageBucket: 'testeney-pp49bm.firebasestorage.app',
});

const messaging = firebase.messaging();

// Handle background messages
messaging.onBackgroundMessage((payload) => {
  console.log('[firebase-messaging-sw.js] Received background message:', payload);

  const notificationTitle = payload.notification?.title || 'New Message';
  const notificationOptions = {
    body: payload.notification?.body || '',
    icon: '/icons/Icon-192.png',
    badge: '/icons/Icon-192.png',
  };

  self.registration.showNotification(notificationTitle, notificationOptions);
});