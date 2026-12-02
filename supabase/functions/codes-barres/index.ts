// Fonction relais « codes-barres » (Supabase Edge Function)
// ---------------------------------------------------------
// Reçoit un code-barres (EAN-13, UPC-A…) et cherche à quoi il correspond :
//   1) eBay France : annonces qui portent ce code (API Browse, paramètre gtin).
//      Les vendeurs français indiquent l'EAN de leurs DVD / Blu-ray : c'est la source
//      qui connaît le mieux les éditions françaises. Si eBay France n'a aucune annonce en
//      cours, on essaie les eBay voisins (Belgique, Allemagne, Italie, Espagne, Royaume-Uni,
//      États-Unis) : beaucoup d'éditions françaises y sont aussi vendues, avec le même code.
//      Pour les premières annonces, on lit aussi la fiche détaillée (« caractéristiques » :
//      titre du film, année, réalisateur, format), bien plus propre que le titre de l'annonce.
//      Utilise les mêmes secrets que « prix-ebay » : EBAY_CLIENT_ID et EBAY_CLIENT_SECRET
//      (gratuit, ~5 000 appels/jour).
//   2) sinon UPCitemdb (formule d'essai gratuite, 100 recherches/jour, surtout US).
// Renvoie les titres trouvés ; le site en déduit le film TMDB.
// Les réponses sont gardées en mémoire pour ne pas user les quotas.
//
// Seuls les membres connectés peuvent l'appeler (option « Verify JWT » activée).
// Installation : voir supabase/2026-12-01_16_codes_barres_installation.md

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

type Fiche = { titre: string | null; annee: string | null; realisateur: string | null; format: string | null };
type Resultat = {
  code: string;
  trouve: boolean;
  titre: string | null;        // titre principal (1re annonce ou produit)
  titres: string[];            // tous les titres d'annonces trouvés (eBay), pour recouper
  fiches: Fiche[];             // caractéristiques lues dans les fiches détaillées eBay
  marque: string | null;
  description: string | null;
  image: string | null;
  source: string;
  pays?: string;               // marché eBay où le code a été trouvé
  restant?: number | null;     // recherches UPCitemdb restantes aujourd'hui
  erreur?: string;
};

const cache = new Map<string, Resultat>();
const vide = (code: string, source: string): Resultat =>
  ({ code, trouve: false, titre: null, titres: [], fiches: [], marque: null, description: null, image: null, source });

function reponse(corps: unknown, status = 200) {
  return new Response(JSON.stringify(corps), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });
}

// ── eBay ──
let jeton: { valeur: string; expire: number } | null = null;
async function jetonEbay(): Promise<string | null> {
  if (jeton && Date.now() < jeton.expire) return jeton.valeur;
  const id = Deno.env.get('EBAY_CLIENT_ID');
  const secret = Deno.env.get('EBAY_CLIENT_SECRET');
  if (!id || !secret) return null; // pas de clés : on passe à la source suivante
  const rep = await fetch('https://api.ebay.com/identity/v1/oauth2/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'Authorization': 'Basic ' + btoa(id + ':' + secret) },
    body: 'grant_type=client_credentials&scope=' + encodeURIComponent('https://api.ebay.com/oauth/api_scope'),
  });
  if (!rep.ok) return null;
  const d = await rep.json();
  jeton = { valeur: d.access_token, expire: Date.now() + (d.expires_in - 300) * 1000 };
  return jeton.valeur;
}

// eBay France d'abord, puis les marchés voisins (interrogés ensemble)
const MARCHES_VOISINS: [string, string][] = [
  ['EBAY_BE', 'fr-BE'], ['EBAY_DE', 'de-DE'], ['EBAY_IT', 'it-IT'], ['EBAY_ES', 'es-ES'], ['EBAY_GB', 'en-GB'], ['EBAY_US', 'en-US'],
];

async function annoncesEbay(tk: string, code: string, marche: string, langue: string): Promise<any[]> {
  // eBay range les codes à 13 chiffres tels quels, et parfois les UPC avec un 0 devant
  const essais = code.length === 12 ? [code, '0' + code] : [code];
  for (const gtin of essais) {
    const rep = await fetch('https://api.ebay.com/buy/browse/v1/item_summary/search?gtin=' + encodeURIComponent(gtin) + '&limit=20', {
      headers: { 'Authorization': 'Bearer ' + tk, 'X-EBAY-C-MARKETPLACE-ID': marche, 'Accept-Language': langue },
    }).catch(() => null);
    if (!rep || !rep.ok) continue;
    const d = await rep.json().catch(() => ({}));
    const items = (d.itemSummaries || []).filter((it: any) => it.title);
    if (items.length) return items;
  }
  return [];
}

// Caractéristiques d'une annonce : noms selon la langue du marché
const ASPECT_TITRE = /^(titre( du film)?|film|movie\/tv title|movie title|film title|title|titel|filmtitel|film-?\/?serientitel|titolo|titolo del film|t[íi]tulo|t[íi]tulo de la pel[íi]cula)$/i;
const ASPECT_ANNEE = /(ann[ée]e|year|jahr|anno|a[ñn]o)/i;
const ASPECT_REAL = /(r[ée]alisat|director|regisseur|regie|regista|direttore)/i;
const ASPECT_FORMAT = /^(format|formato|type de support|support)$/i;
async function ficheEbay(tk: string, item: any, marche: string, langue: string): Promise<Fiche | null> {
  if (!item.itemId) return null;
  const rep = await fetch('https://api.ebay.com/buy/browse/v1/item/' + encodeURIComponent(item.itemId) + '?fieldgroups=PRODUCT', {
    headers: { 'Authorization': 'Bearer ' + tk, 'X-EBAY-C-MARKETPLACE-ID': marche, 'Accept-Language': langue },
  }).catch(() => null);
  if (!rep || !rep.ok) return null;
  const d = await rep.json().catch(() => ({}));
  const aspects: { name: string; value: string }[] = [
    ...(d.localizedAspects || []),
    ...((d.product && d.product.aspectGroups) || []).flatMap((g: any) => (g.aspects || []).map((a: any) => ({ name: a.localizedName, value: (a.localizedValues || [])[0] }))),
  ].filter((a) => a && a.name && a.value);
  const val = (re: RegExp) => { const a = aspects.find((x) => re.test(String(x.name).trim())); return a ? String(a.value).trim().slice(0, 200) : null; };
  const annee = (val(ASPECT_ANNEE) || '').match(/\b(19|20)\d\d\b/);
  const fiche: Fiche = {
    titre: val(ASPECT_TITRE) || (d.product && d.product.title ? String(d.product.title).slice(0, 200) : null),
    annee: annee ? annee[0] : null,
    realisateur: val(ASPECT_REAL),
    format: val(ASPECT_FORMAT),
  };
  return fiche.titre || fiche.annee || fiche.realisateur ? fiche : null;
}

async function chercherEbay(code: string): Promise<Resultat | null> {
  const tk = await jetonEbay();
  if (!tk) return null;
  let marche = 'EBAY_FR', langue = 'fr-FR';
  let items = await annoncesEbay(tk, code, marche, langue);
  if (!items.length) {
    const autres = await Promise.all(MARCHES_VOISINS.map(([m, l]) => annoncesEbay(tk, code, m, l).catch(() => [])));
    const i = autres.findIndex((x) => x.length);
    if (i < 0) return null;
    items = autres[i]; [marche, langue] = MARCHES_VOISINS[i];
  }
  // Fiches détaillées des 3 premières annonces (en parallèle)
  const fiches = (await Promise.all(items.slice(0, 3).map((it: any) => ficheEbay(tk, it, marche, langue).catch(() => null))))
    .filter(Boolean) as Fiche[];
  return {
    code, trouve: true, source: 'eBay', pays: marche,
    titre: items[0].title,
    titres: [...new Set(items.map((it: any) => String(it.title)))].slice(0, 12) as string[],
    fiches,
    marque: null, description: null,
    image: items[0].image?.imageUrl || null,
  };
}

// ── UPCitemdb ──
async function chercherUpcitemdb(code: string): Promise<Resultat> {
  const rep = await fetch('https://api.upcitemdb.com/prod/trial/lookup?upc=' + encodeURIComponent(code), {
    headers: { 'Accept': 'application/json', 'User-Agent': 'MaVideotheque/1.0 (scan de codes-barres)' },
  });
  const restant = Number(rep.headers.get('X-RateLimit-Remaining'));
  const base = { ...vide(code, 'UPCitemdb'), restant: isFinite(restant) ? restant : null };
  if (rep.status === 429) return { ...base, erreur: 'limite' };
  const data = await rep.json().catch(() => ({}));
  if (data.code === 'INVALID_UPC') return { ...base, erreur: 'code_invalide' };
  const item = Array.isArray(data.items) && data.items[0];
  if (!rep.ok && !item) return { ...base, erreur: 'service_' + rep.status };
  if (!item) return base;
  return {
    ...base, trouve: true,
    titre: item.title || null,
    titres: item.title ? [item.title] : [],
    marque: item.brand || null,
    description: item.description ? String(item.description).slice(0, 400) : null,
    image: Array.isArray(item.images) && item.images[0] ? item.images[0] : null,
  };
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    const { code } = await req.json().catch(() => ({ code: '' }));
    const propre = String(code || '').replace(/\D/g, '');
    if (propre.length < 8 || propre.length > 14) return reponse({ erreur: 'code_invalide' }, 400);
    const deja = cache.get(propre);
    if (deja) return reponse({ ...deja, cache: true });
    const ebay = await chercherEbay(propre).catch(() => null);
    const res = ebay || await chercherUpcitemdb(propre);
    // On ne garde en mémoire que les vraies réponses (pas les erreurs de quota ou de service)
    if (!res.erreur || res.erreur === 'code_invalide') cache.set(propre, res);
    if (cache.size > 2000) cache.clear();
    return reponse(res);
  } catch (e) {
    return reponse({ erreur: String((e as Error).message || e) }, 500);
  }
});
