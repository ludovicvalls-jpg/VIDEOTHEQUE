// Service worker : il rend le site installable comme une application et reçoit les notifications push.
// Il ne met RIEN en cache : chaque ouverture charge la dernière version publiée,
// donc aucun risque de rester bloqué sur une ancienne version du site.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', event => event.waitUntil(self.clients.claim()));
self.addEventListener('fetch', () => {}); // laisse le navigateur gérer toutes les requêtes normalement

// ── Notifications push (envoyées par l'Edge Function « notifications-push ») ──
// Contenu : {titre, texte, ouvrir, tag, badge}. « badge » = nombre de choses non lues,
// affiché en pastille sur l'icône de l'appli installée (là où le système le permet).
self.addEventListener('push', event => {
  let d = {};
  try { d = event.data ? event.data.json() : {}; } catch (e) { d = { texte: event.data ? event.data.text() : '' }; }
  event.waitUntil((async () => {
    if (typeof d.badge === 'number' && self.navigator && 'setAppBadge' in self.navigator) {
      try { d.badge > 0 ? await self.navigator.setAppBadge(d.badge) : await self.navigator.clearAppBadge(); } catch (e) {}
    }
    // Le site est ouvert et visible : pas de notification système, la page affiche déjà tout
    const fenetres = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    if (fenetres.some(f => f.visibilityState === 'visible' && f.focused)) return;
    await self.registration.showNotification(d.titre || 'Ma Vidéothèque', {
      body: d.texte || '',
      icon: '/icons/icon-192.png',
      badge: '/icons/icon-192.png',
      tag: d.tag || 'ma-videotheque',
      renotify: !!d.tag,
      data: { ouvrir: d.ouvrir || '', notif: d.notif || '', membre: d.membre || '' }
    });
  })());
});

// Clic sur la notification : on revient sur le site (onglet déjà ouvert si possible) à la bonne page
self.addEventListener('notificationclick', event => {
  event.notification.close();
  // notif : id de la notification du site ; membre : auteur du message privé
  const { ouvrir = '', notif = '', membre = '' } = event.notification.data || {};
  event.waitUntil((async () => {
    const fenetres = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    const f = fenetres.find(x => new URL(x.url).origin === self.location.origin);
    if (f) {
      await f.focus();
      f.postMessage({ type: 'notification-ouvrir', ouvrir, notif, membre });
      return;
    }
    const p = new URLSearchParams();
    Object.entries({ ouvrir, notif, membre }).forEach(([k, v]) => { if (v) p.set(k, v); });
    await self.clients.openWindow('/' + (ouvrir ? '?' + p : ''));
  })());
});
