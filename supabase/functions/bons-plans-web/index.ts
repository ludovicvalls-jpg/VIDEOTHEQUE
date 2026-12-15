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

async function bonsPlans(): Promise<BonPlan[]> {
  if (cache && Date.now() - cache.quand < DUREE_CACHE) return cache.plans;
  const listes = await Promise.all(FLUX.map((f) => lireFlux(f.url, f.groupe).catch(() => [])));
  const vus = new Set<string>();
  const limite = Date.now() - JOURS_MAX * 86400000;
  const frais = listes.flat()
    .filter((p) => { if (vus.has(p.lien)) return false; vus.add(p.lien); return true; })
    .filter((p) => !p.date || new Date(p.date).getTime() >= limite)
    .sort((a, b) => new Date(b.date).getTime() - new Date(a.date).getTime());
  const garde = await historique(frais, limite).catch(() => null);
  const plans = garde && garde.length ? garde : frais.slice(0, 40);
  // On ne remplace le cache que si on a bien reçu quelque chose
  if (plans.length || !cache) cache = { quand: Date.now(), plans };
  return cache.plans;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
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
