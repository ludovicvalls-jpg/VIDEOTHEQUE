// Fonction relais « bons-plans-web » (Supabase Edge Function)
// -----------------------------------------------------------
// Lit les flux RSS publics de Dealabs (groupes Blu-ray, Blu-ray 4K et DVD)
// et renvoie les bons plans récents : titre, magasin, prix, image, lien.
// Les flux sont gardés en mémoire 30 minutes pour ne pas solliciter Dealabs
// à chaque visite. Aucune clé n'est nécessaire.
//
// Historique : Dealabs ne donne que les 30 derniers bons plans de chaque flux (1 à 2 jours
// pour les Blu-ray). Chaque bon plan lu est donc rangé dans la table bons_plans_web
// (script supabase/2026-12-15_41_bons_plans_historique.sql), et la fonction renvoie ceux
// des 21 derniers jours. Sans la table, elle se contente des flux, comme avant.
//
// Seuls les membres connectés peuvent l'appeler (option « Verify JWT » activée).
// Installation : voir supabase/2026-11-08_09_bons_plans_web_installation.md

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, GET, OPTIONS',
};

// « Verify JWT » ne suffit pas : la clé publique (anon) du site est elle aussi un JWT valide,
// donc n'importe qui pourrait appeler la fonction. On vérifie que le jeton est celui d'un membre connecté.
async function membreConnecte(req: Request): Promise<boolean> {
  const auth = req.headers.get('Authorization') || '';
  const url = Deno.env.get('SUPABASE_URL'), anon = Deno.env.get('SUPABASE_ANON_KEY');
  if (!auth.startsWith('Bearer ') || !url || !anon) return false;
  try {
    const rep = await fetch(url + '/auth/v1/user', { headers: { Authorization: auth, apikey: anon } });
    if (!rep.ok) return false;
    const u = await rep.json();
    return !!(u && u.id);
  } catch { return false; }
}

const FLUX = [
  { url: 'https://www.dealabs.com/rss/groupe/blu-ray', groupe: 'Blu-ray' },
  { url: 'https://www.dealabs.com/rss/groupe/blu-ray-4k', groupe: '4K' },
  { url: 'https://www.dealabs.com/rss/groupe/dvd', groupe: 'DVD' },
];
const DUREE_CACHE = 30 * 60 * 1000;
const JOURS_MAX = 21;

type BonPlan = {
  titre: string; lien: string; date: string; magasin: string | null;
  prix: string | null; image: string | null; groupe: string;
};

let cache: { quand: number; plans: BonPlan[] } | null = null;

function decoder(s: string): string {
  return s.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1')
    .replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"').replace(/&#0?39;/g, "'").trim();
}
const attr = (bloc: string, re: RegExp) => { const m = bloc.match(re); return m ? decoder(m[1]) : null; };

async function lireFlux(url: string, groupe: string): Promise<BonPlan[]> {
  const rep = await fetch(url, { headers: { 'User-Agent': 'MaVideotheque/1.0 (lecteur RSS)' } });
  if (!rep.ok) return [];
  const xml = await rep.text();
  const items = xml.match(/<item>[\s\S]*?<\/item>/g) || [];
  return items.map((it) => ({
    titre: attr(it, /<title>([\s\S]*?)<\/title>/) || '',
    // Sans les « ?utm_… » : ils changent d'un flux à l'autre pour le même bon plan
    lien: (attr(it, /<link>([\s\S]*?)<\/link>/) || '').split('?')[0],
    date: attr(it, /<pubDate>([\s\S]*?)<\/pubDate>/) || '',
    magasin: attr(it, /<pepper:merchant[^>]*\bname="([^"]*)"/),
    prix: attr(it, /<pepper:merchant[^>]*\bprice="([^"]*)"/),
    image: attr(it, /<media:content[^>]*\burl="([^"]*)"/),
    groupe,
  })).filter((p) => p.titre && /^https:\/\/www\.dealabs\.com\//.test(p.lien));
}

// ── Historique dans la table bons_plans_web (clé de service, jamais envoyée au site) ──
const SB_URL = Deno.env.get('SUPABASE_URL') || '';
const SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || '';
const MAX_HISTORIQUE = 400;
const idDealabs = (lien: string) => (lien.match(/-(\d+)$/) || [])[1] || null;
function base(chemin: string, init: RequestInit = {}) {
  return fetch(SB_URL + '/rest/v1/' + chemin, {
    ...init,
    headers: { apikey: SERVICE, Authorization: 'Bearer ' + SERVICE, 'Content-Type': 'application/json', ...(init.headers || {}) },
  });
}
// Range les bons plans lus, efface ceux de plus de 21 jours, puis relit l'historique.
// null = table absente ou base injoignable : on se contentera des flux.
async function historique(frais: BonPlan[], limite: number): Promise<BonPlan[] | null> {
  if (!SB_URL || !SERVICE) return null;
  const lignes = frais.map((p) => {
    const t = new Date(p.date).getTime();
    return { id: idDealabs(p.lien), titre: p.titre, lien: p.lien, date: new Date(isNaN(t) ? Date.now() : t).toISOString(),
      magasin: p.magasin, prix: p.prix, image: p.image, groupe: p.groupe };
  }).filter((l) => l.id);
  if (lignes.length) {
    const rep = await base('bons_plans_web?on_conflict=id', {
      method: 'POST', headers: { Prefer: 'resolution=merge-duplicates,return=minimal' }, body: JSON.stringify(lignes),
    });
    if (!rep.ok) return null;
  }
  const depuis = new Date(limite).toISOString();
  await base('bons_plans_web?date=lt.' + encodeURIComponent(depuis), { method: 'DELETE' }).catch(() => {});
  const rep = await base('bons_plans_web?select=titre,lien,date,magasin,prix,image,groupe&date=gte.'
    + encodeURIComponent(depuis) + '&order=date.desc&limit=' + MAX_HISTORIQUE);
  if (!rep.ok) return null;
  const rows = await rep.json();
  return Array.isArray(rows) ? rows : null;
}

// ── Alerte wantlist (script supabase/2026-12-15_42_alerte_wantlist_bons_plans.sql) ──
// Un bon plan correspond à un film de wantlist si son titre, débarrassé des mots de format
// (« Blu-ray 4K », « Coffret », « Édition collector »…), est celui du film ; et si la wantlist
// précise un format, le bon plan doit le contenir. Même règle côté site (bonPlanCorrespond).
// ⚠️ Toute modification ici doit être recopiée dans index.html.
const normal = (s: string) => s.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase()
  .replace(/[’'`]/g, "'").replace(/&/g, ' et ').replace(/[^a-z0-9']+/g, ' ').trim();
const TETE_FORMAT = /^\s*(?:(?:blu[- ]?ray|4k|uhd|ultra\s?hd|dvd|coffret|collection|collector|steelbook|combo|l['’]int[ée]grale|int[ée]grale|et|en)(?![\p{L}\d])|[+&\/:\-–—])\s*/iu;
const COUPE_FORMAT = /\s+(?:[-–—,]\s|en\s+(?:4k|blu|dvd|uhd)|[ée]dition(?![\p{L}])|version(?![\p{L}])|coffret(?![\p{L}])|combo(?![\p{L}])|steelbook(?![\p{L}])|collector(?![\p{L}])|\+\s|4k(?![\p{L}\d])|uhd(?![\p{L}])|ultra\s?hd(?![\p{L}])|blu[- ]?ray(?![\p{L}])|dvd(?![\p{L}])|via\s|chez\s|à\s+\d)/iu;
function titresDuBonPlan(titre: string): string[] {
  let t = titre.replace(/\[[^\]]*\]/g, ' ').replace(/\([^)]*\)/g, ' ').replace(/\s+/g, ' ').trim();
  if (/^(?:s[ée]lection|lot\s|\d+\s+(?:blu|dvd|films?|4k)|graveur|meuble)/i.test(t)) return [];   // pas un film précis
  for (let i = 0; i < 12; i++) { const u = t.replace(TETE_FORMAT, ''); if (u === t) break; t = u; }
  const coupe = t.split(COUPE_FORMAT)[0];
  return [...new Set([normal(t), normal(coupe)])].filter((x) => x.length >= 2);
}
const FORMATS_BON_PLAN: Record<string, RegExp> = { DVD: /dvd/i, BLURAY: /blu.?ray/i, BLURAY4K: /4k|uhd|ultra\s?hd/i };
function bonPlanCorrespond(titrePlan: string, titreFilm: string, format: string): boolean {
  if (format && (!FORMATS_BON_PLAN[format] || !FORMATS_BON_PLAN[format].test(titrePlan))) return false;
  const w = normal(titreFilm || '');
  if (!w) return false;
  return titresDuBonPlan(titrePlan).some((c) => c === w
    || (w.split(' ').length >= 2 && w.length >= 8 && c.startsWith(w + ' ')
      && !/^(?:\d|ii|iii|iv|v|vi|partie|chapitre|saison|vol)(?![a-z])/.test(c.slice(w.length + 1))));
}
// Compare TOUS les bons plans de la rubrique (21 jours) à toutes les wantlists, à chaque passage :
// un membre qui ajoute un film à sa wantlist est prévenu même si le bon plan était déjà là.
// La table bons_plans_alertes (script supabase/2026-12-19_43_alerte_wantlist_par_membre.sql)
// retient qui a été prévenu de quel bon plan : jamais deux fois la même alerte.
async function alerterWantlists(limite: number) {
  const rep = await base('bons_plans_web?select=id,titre,lien,prix,magasin&date=gte.'
    + encodeURIComponent(new Date(limite).toISOString()) + '&order=date.desc&limit=' + MAX_HISTORIQUE);
  if (!rep.ok) return;
  const plans = await rep.json();
  if (!Array.isArray(plans) || !plans.length) return;
  const souhaits: any[] = [];
  for (let debut = 0; debut < 20000; debut += 1000) {    // toute la wantlist, par pages de 1000
    const r = await base('wantlist?select=user_id,title,format&order=id', { headers: { Range: debut + '-' + (debut + 999) } });
    if (!r.ok) return;
    const page = await r.json();
    souhaits.push(...page);
    if (page.length < 1000) break;
  }
  const trouves = new Map<string, any>();                // « membre|bon plan » → notification
  for (const p of plans) {
    for (const w of souhaits) {
      const cle = w.user_id + '|' + p.id;
      if (!w.user_id || trouves.has(cle) || !bonPlanCorrespond(p.titre, w.title, w.format || '')) continue;
      trouves.set(cle, { user_id: w.user_id, type: 'bon_plan_web', seen: false,
        meta: { titre: w.title, bon_plan: p.titre, prix: p.prix, magasin: p.magasin, lien: p.lien, id: p.id } });
    }
  }
  if (!trouves.size) return;
  // On réserve les couples : la base ne renvoie que ceux qui n'avaient encore jamais été alertés
  const r = await base('bons_plans_alertes?on_conflict=user_id,plan_id', {
    method: 'POST', headers: { Prefer: 'resolution=ignore-duplicates,return=representation' },
    body: JSON.stringify([...trouves.values()].map((n) => ({ user_id: n.user_id, plan_id: n.meta.id }))),
  });
  if (!r.ok) return;                                     // script 43 pas encore exécuté
  const nouveaux = await r.json();
  if (!Array.isArray(nouveaux) || !nouveaux.length) return;
  const envois = nouveaux.map((a: any) => trouves.get(a.user_id + '|' + a.plan_id)).filter(Boolean);
  const n = await base('notifications', { method: 'POST', headers: { Prefer: 'return=minimal' }, body: JSON.stringify(envois) });
  if (!n.ok) {                                           // échec : on libère les couples, nouvel essai au prochain passage
    for (const a of nouveaux) {
      await base('bons_plans_alertes?user_id=eq.' + a.user_id + '&plan_id=eq.' + encodeURIComponent(a.plan_id),
        { method: 'DELETE' }).catch(() => {});
    }
  }
}

async function bonsPlans(force = false): Promise<BonPlan[]> {
  if (!force && cache && Date.now() - cache.quand < DUREE_CACHE) return cache.plans;
  const listes = await Promise.all(FLUX.map((f) => lireFlux(f.url, f.groupe).catch(() => [])));
  const vus = new Set<string>();
  const limite = Date.now() - JOURS_MAX * 86400000;
  const frais = listes.flat()
    .filter((p) => { if (vus.has(p.lien)) return false; vus.add(p.lien); return true; })
    .filter((p) => !p.date || new Date(p.date).getTime() >= limite)
    .sort((a, b) => new Date(b.date).getTime() - new Date(a.date).getTime());
  const garde = await historique(frais, limite).catch(() => null);
  if (garde) await alerterWantlists(limite).catch(() => {});
  const plans = garde && garde.length ? garde : frais.slice(0, 40);
  // On ne remplace le cache que si on a bien reçu quelque chose
  if (plans.length || !cache) cache = { quand: Date.now(), plans };
  return cache.plans;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  // Tâche programmée « bons-plans-alertes » (pg_cron, toutes les 30 min) : même secret que le
  // rappel du quiz (PUSH_WEBHOOK_SECRET). Relit Dealabs sans attendre la visite d'un membre.
  const secret = Deno.env.get('PUSH_WEBHOOK_SECRET');
  if (secret && req.headers.get('x-push-secret') === secret) {
    const plans = await bonsPlans(true).catch(() => []);
    return new Response(JSON.stringify({ ok: true, plans: plans.length }), { headers: { 'Content-Type': 'application/json' } });
  }
  if (!(await membreConnecte(req))) {
    return new Response(JSON.stringify({ erreur: 'non_connecte' }), { status: 401, headers: { ...CORS, 'Content-Type': 'application/json' } });
  }
  try {
    const plans = await bonsPlans();
    return new Response(JSON.stringify({ plans, source: 'Dealabs' }), {
      headers: { ...CORS, 'Content-Type': 'application/json' },
    });
  } catch (e) {
    return new Response(JSON.stringify({ erreur: String((e as Error).message || e) }), {
      status: 500, headers: { ...CORS, 'Content-Type': 'application/json' },
    });
  }
});
