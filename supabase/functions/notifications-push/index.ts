// Fonction « notifications-push » (Supabase Edge Function)
// --------------------------------------------------------
// Appelée par deux « Database Webhooks » de Supabase, à chaque nouvelle ligne dans
// public.notifications et public.messages. Elle envoie une notification push à tous les
// appareils abonnés du destinataire (table push_abonnements), avec le nombre de choses non lues
// pour la pastille de l'icône de l'appli.
//
// Appelée aussi chaque jour par la tâche pg_cron « rappel-quiz-du-jour » ({type: 'RAPPEL_QUIZ'}) : rappel du quiz.
//
// Ce n'est pas un membre qui l'appelle : on vérifie l'en-tête secret x-push-secret
// (secret PUSH_WEBHOOK_SECRET). Option « Verify JWT » à DÉSACTIVER pour cette fonction.
// Secrets : VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, VAPID_SUBJECT, PUSH_WEBHOOK_SECRET
// (SUPABASE_URL et SUPABASE_SERVICE_ROLE_KEY sont fournis automatiquement).
// Installation : voir supabase/2026-12-14_35_notifications_push_installation.md

import webpush from 'npm:web-push@3.6.7';

const URL_SB = Deno.env.get('SUPABASE_URL')!;
const CLE_SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;

// Petit client REST (clé de service : passe outre les règles d'accès, à n'utiliser qu'ici)
async function rest(chemin: string, init: RequestInit = {}): Promise<Response> {
  return await fetch(URL_SB + '/rest/v1/' + chemin, {
    ...init,
    headers: { apikey: CLE_SERVICE, Authorization: 'Bearer ' + CLE_SERVICE, 'Content-Type': 'application/json', ...(init.headers || {}) },
  });
}
async function lire(chemin: string): Promise<any[]> {
  const r = await rest(chemin);
  return r.ok ? await r.json() : [];
}
async function compter(chemin: string): Promise<number> {
  const r = await rest(chemin, { method: 'HEAD', headers: { Prefer: 'count=exact' } });
  const total = (r.headers.get('content-range') || '').split('/')[1];
  return Number(total) || 0;
}
const court = (s: unknown, n: number) => { const t = String(s || '').replace(/\[gif:[A-Za-z0-9]+\]/g, 'GIF').replace(/\s+/g, ' ').trim(); return t.length > n ? t.slice(0, n - 1) + '…' : t; };

// Texte de la notification selon son type (mêmes phrases que la cloche du site)
function texteNotification(n: any, de: string): { titre: string; texte: string; ouvrir: string; tag: string } | null {
  const m = n.meta || {};
  const t = m.titre ? ' « ' + court(m.titre, 60) + ' »' : '';
  switch (n.type) {
    case 'mention': return { titre: de + ' t\'a mentionné', texte: 'Dans Le Fil', ouvrir: 'mur', tag: 'mention' };
    case 'note_comment': return { titre: de + ' a commenté ta note', texte: 'Va voir sa réponse', ouvrir: 'messages', tag: 'note' };
    case 'reaction': return { titre: '❤️ ' + de + ' a aimé', texte: (m.cible_type === 'note' ? 'Ton avis' : m.cible_type === 'ajouts' ? 'Ton ajout' : m.cible_type === 'deal' ? 'Ton bon plan' : 'Ta publication') + t, ouvrir: 'accueil', tag: 'reaction' };
    case 'commentaire': return { titre: '💬 ' + de + ' a ' + (m.auteur ? '' : 'aussi ') + 'commenté', texte: (m.auteur ? 'Ta publication' : 'Une publication que tu as commentée') + t, ouvrir: 'accueil', tag: 'commentaire' };
    case 'new_deal': return { titre: '🔥 Nouveau bon plan', texte: n.deal_title ? court(n.deal_title, 90) : de + ' a partagé un bon plan', ouvrir: 'deals', tag: 'deal' };
    case 'wantlist_match': return { titre: '🎯 Un film de ta wantlist est dispo', texte: de + ' le propose', ouvrir: 'market', tag: 'wantlist' };
    // Bon plan Dealabs qui correspond à un film de la wantlist (fonction bons-plans-web)
    case 'bon_plan_web': return { titre: '🔥 ' + court(m.titre || 'Un film de ta wantlist', 60) + ' en promo',
      texte: [m.prix, m.magasin ? 'chez ' + m.magasin : ''].filter(Boolean).join(' ') || court(m.bon_plan, 90),
      ouvrir: 'deals', tag: 'bonplan-' + (m.id || '') };
    // L'ami parrainé a rangé ses 10 films (script 2027-01-01_49_boosters_a_gagner.sql)
    case 'booster': return { titre: 'Tu as gagné un booster !', texte: de + ' a rangé ses 10 films', ouvrir: 'boosters', tag: 'booster' };
    default: return null;
  }
}

// Envoie une même notification à une liste d'abonnements ; oublie ceux qui ont expiré
async function envoyer(abos: any[], charge: string, urgence: 'high' | 'normal'): Promise<number> {
  webpush.setVapidDetails(Deno.env.get('VAPID_SUBJECT') || 'mailto:contact@example.com', Deno.env.get('VAPID_PUBLIC_KEY')!, Deno.env.get('VAPID_PRIVATE_KEY')!);
  let envoyes = 0;
  await Promise.all(abos.map(async (a) => {
    try {
      await webpush.sendNotification({ endpoint: a.endpoint, keys: { p256dh: a.p256dh, auth: a.auth } }, charge, { TTL: 86400, urgency: urgence });
      envoyes++;
    } catch (e: any) {
      if (e?.statusCode === 404 || e?.statusCode === 410) await rest('push_abonnements?id=eq.' + a.id, { method: 'DELETE' });
      else console.warn('Push non envoyé :', e?.statusCode, e?.body || e?.message);
    }
  }));
  return envoyes;
}

// ── Rappel quotidien du quiz (tâche pg_cron, script 2026-12-14_36_rappel_quiz_push.sql) ──
// Membres abonnés, rappel non coupé (profiles.rappel_quiz), pas encore de partie aujourd'hui (heure de Paris).
const jourParis = (d: Date) => new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Paris', year: 'numeric', month: '2-digit', day: '2-digit' }).format(d);
async function rappelQuiz(): Promise<Response> {
  const aujourdhui = jourParis(new Date());
  const abos = await lire('push_abonnements?select=id,user_id,endpoint,p256dh,auth');
  const membres = [...new Set(abos.map((a) => a.user_id))];
  if (!membres.length) return new Response(JSON.stringify({ envoyes: 0 }));
  const liste = membres.join(',');
  const debut = jourParis(new Date(Date.now() - 45 * 86400000));
  const [profils, parties] = await Promise.all([
    lire('profiles?select=id,rappel_quiz&id=in.(' + liste + ')'),
    lire('quiz_parties?select=user_id,jour&jour=gte.' + debut + '&user_id=in.(' + liste + ')'),
  ]);
  const coupe = new Set(profils.filter((p) => p.rappel_quiz === false).map((p) => p.id));
  const jours = new Map<string, Set<string>>();
  parties.forEach((p) => { if (!jours.has(p.user_id)) jours.set(p.user_id, new Set()); jours.get(p.user_id)!.add(p.jour); });
  let envoyes = 0;
  for (const uid of membres) {
    const j = jours.get(uid) || new Set<string>();
    if (coupe.has(uid) || j.has(aujourdhui)) continue; // ne veut pas de rappel, ou a déjà joué
    // Série 🔥 : jours joués d'affilée jusqu'à hier
    let serie = 0;
    for (let k = 1; k <= 45; k++) { if (j.has(jourParis(new Date(Date.now() - k * 86400000)))) serie++; else break; }
    const charge = JSON.stringify(serie >= 2
      ? { titre: '🔥 Ta série de ' + serie + ' jours est en jeu !', texte: 'Joue le quiz du jour avant minuit pour la garder.', ouvrir: 'quiz', tag: 'quiz' }
      : { titre: '🎯 Le quiz du jour t\'attend', texte: '70 secondes pour retrouver le film mystère du jour.', ouvrir: 'quiz', tag: 'quiz' });
    envoyes += await envoyer(abos.filter((a) => a.user_id === uid), charge, 'normal');
  }
  return new Response(JSON.stringify({ envoyes }), { headers: { 'Content-Type': 'application/json' } });
}

Deno.serve(async (req) => {
  const secret = Deno.env.get('PUSH_WEBHOOK_SECRET');
  if (!secret || req.headers.get('x-push-secret') !== secret) return new Response('Interdit', { status: 401 });

  let corps: any;
  try { corps = await req.json(); } catch { return new Response('JSON attendu', { status: 400 }); }
  if (corps?.type === 'RAPPEL_QUIZ') return await rappelQuiz();
  if (corps?.type !== 'INSERT' || !corps.record) return new Response('ignoré');
  const r = corps.record, table = corps.table;

  const dest: string | undefined = table === 'messages' ? r.to_user_id : table === 'notifications' ? r.user_id : undefined;
  if (!dest || dest === r.from_user_id) return new Response('ignoré');

  const [abos, profils] = await Promise.all([
    lire('push_abonnements?select=id,endpoint,p256dh,auth&user_id=eq.' + dest),
    lire('profiles?select=id,username,notify_mentions,notify_deals&id=in.(' + [dest, r.from_user_id].filter(Boolean).join(',') + ')'),
  ]);
  if (!abos.length) return new Response('pas d\'appareil');
  const profilDest = profils.find((p) => p.id === dest) || {};
  const de = court((profils.find((p) => p.id === r.from_user_id) || {}).username || 'Un membre', 30);

  let contenu: { titre: string; texte: string; ouvrir: string; tag: string } | null;
  if (table === 'messages') {
    contenu = { titre: '✉️ ' + de, texte: court(r.content, 120), ouvrir: 'messages', tag: 'message-' + r.from_user_id };
  } else {
    // Mêmes préférences que la cloche du site
    if (r.type === 'mention' && profilDest.notify_mentions === false) return new Response('préférence');
    if (r.type === 'new_deal' && profilDest.notify_deals === false) return new Response('préférence');
    contenu = texteNotification(r, de);
  }
  if (!contenu) return new Response('type ignoré');

  // Pastille de l'icône : messages non lus + notifications non lues
  const [nbMsg, nbNotif] = await Promise.all([
    compter('messages?select=id&to_user_id=eq.' + dest + '&seen=eq.false'),
    compter('notifications?select=id&user_id=eq.' + dest + '&seen=eq.false'),
  ]);

  // notif / membre : le clic mène droit à ce dont parle la notification (ou à la conversation)
  const charge = JSON.stringify({ ...contenu, badge: nbMsg + nbNotif, ...(table === 'messages' ? { membre: r.from_user_id } : { notif: r.id }) });
  const envoyes = await envoyer(abos, charge, table === 'messages' ? 'high' : 'normal');
  return new Response(JSON.stringify({ envoyes }), { headers: { 'Content-Type': 'application/json' } });
});
