// Fonction relais « codes-barres » (Supabase Edge Function)
// ---------------------------------------------------------
// Reçoit un code-barres (EAN-13, UPC-A…) et cherche à quoi il correspond :
//   1) eBay France : annonces qui portent ce code (API Browse, paramètre gtin).
//      Les vendeurs français indiquent l'EAN de leurs DVD / Blu-ray : c'est la source
//      qui connaît le mieux les éditions françaises. Si eBay France n'a aucune annonce en
//      cours, on essaie les eBay voisins (Belgique, Allemagne, Italie, Espagne, Royaume-Uni,
//      États-Unis) : beaucoup d'éditions françaises y sont aussi vendues, avec le même code.
//      Pour les premières annonces, on lit aussi la fiche détaillée (« caractéristiques » :
//      titre du film, année, réalisateur, format), bien plus propre que le titre de l'annonce,
//      et on vérifie que l'annonce porte vraiment ce code : eBay complète ses résultats avec
//      des annonces sans rapport, qui faisaient trouver le mauvais film. Si aucune ne le porte,
//      seule la 1re annonce est gardée et la réponse est marquée « incertain ».
//      Utilise les mêmes secrets que « prix-ebay » : EBAY_CLIENT_ID et EBAY_CLIENT_SECRET
//      (gratuit, ~5 000 appels/jour).
//   2) sinon (ou si eBay n'est pas sûr) EAN-DB (ean-db.com, payant à l'unité, seules les
//      recherches réussies sont décomptées ; secret EANDB_JWT, ignoré s'il manque) ;
//   3) sinon une recherche web du code (Brave Search API, secret BRAVE_SEARCH_KEY, ignorée s'il
//      manque) : titres des résultats des boutiques (Fnac, Cultura, Leclerc, Gibert, Momox…) ;
//   4) sinon UPCitemdb (formule d'essai gratuite, 100 recherches/jour, surtout US).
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

// « Verify JWT » ne suffit pas : la clé publique (anon) du site est elle aussi un JWT valide,
// donc n'importe qui pourrait appeler la fonction. On vérifie que le jeton est celui d'un membre connecté.
// Limite par membre (EAN-DB est payant, Brave et UPCitemdb ont des quotas) : LIMITE_HEURE recherches
// non mises en cache par heure et par membre, comptées en mémoire de la fonction.
const LIMITE_HEURE = 120;
const compteurs = new Map<string, { debut: number; n: number }>();
const membreDe = new WeakMap<Request, string>(); // membre de chaque requête
function tropDeRecherches(id: string): boolean {
  const maintenant = Date.now();
  const c = compteurs.get(id);
  if (!c || maintenant - c.debut > 3600_000) { compteurs.set(id, { debut: maintenant, n: 1 }); return false; }
  c.n++;
  if (compteurs.size > 5000) compteurs.clear();
  return c.n > LIMITE_HEURE;
}
async function membreConnecte(req: Request): Promise<boolean> {
  const auth = req.headers.get('Authorization') || '';
  const url = Deno.env.get('SUPABASE_URL'), anon = Deno.env.get('SUPABASE_ANON_KEY');
  if (!auth.startsWith('Bearer ') || !url || !anon) return false;
  try {
    const rep = await fetch(url + '/auth/v1/user', { headers: { Authorization: auth, apikey: anon } });
    if (!rep.ok) return false;
    const u = await rep.json();
    if (u && u.id) membreDe.set(req, String(u.id));
    return membreDe.has(req);
  } catch { return false; }
}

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
  incertain?: boolean;         // aucune annonce ne porte vraiment ce code : film à vérifier
  eandb?: string;              // état de l'interrogation EAN-DB (diagnostic)
  web?: string;                // état de la recherche web Brave (diagnostic)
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

// Caractéristiques d'une annonce : noms selon la langue du marché.
// Titre : tout nom qui contient « titre / title / titel / titolo / título », sauf les sous-titres.
const ASPECT_TITRE = /(titre|title|titel|titolo|t[íi]tulo)/i;
const ASPECT_PAS_TITRE = /(sous|sub|unter|sotto|subt)[\s-]?(titre|title|titel|titol|t[íi]tul)|langue|language|sprache|lingua|idioma/i;
const ASPECT_FILM = /^(film|movie|pel[íi]cula)$/i;
const ASPECT_ANNEE = /(ann[ée]e|year|jahr|anno|a[ñn]o)/i;
const ASPECT_REAL = /(r[ée]alisat|director|regisseur|regie|regista|direttore)/i;
const ASPECT_FORMAT = /^(format|formato|type de support|support)$/i;
const ASPECT_CODE = /(ean|upc|gtin|isbn|code[\s-]?barre|barcode)/i;

type Detail = { fiche: Fiche | null; porteLeCode: boolean };
async function detailEbay(tk: string, item: any, code: string, marche: string, langue: string): Promise<Detail | null> {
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
  // L'annonce porte-t-elle vraiment ce code ? (eBay complète ses résultats avec des annonces sans rapport)
  const sansZeros = (s: string) => String(s || '').replace(/\D/g, '').replace(/^0+/, '');
  const cible = sansZeros(code);
  const codes = [d.gtin, d.upc, d.ean, ...((d.product && d.product.gtins) || []),
    ...aspects.filter((a) => ASPECT_CODE.test(a.name)).map((a) => a.value)].filter(Boolean).flatMap((c) => String(c).split(/[,;\s]+/));
  const porteLeCode = codes.some((c) => sansZeros(c) === cible);
  const val = (re: RegExp, sauf?: RegExp) => {
    const a = aspects.find((x) => re.test(String(x.name).trim()) && !(sauf && sauf.test(String(x.name))));
    return a ? String(a.value).trim().slice(0, 200) : null;
  };
  const annee = (val(ASPECT_ANNEE) || '').match(/\b(19|20)\d\d\b/);
  const fiche: Fiche = {
    titre: val(ASPECT_TITRE, ASPECT_PAS_TITRE) || val(ASPECT_FILM) || (d.product && d.product.title ? String(d.product.title).slice(0, 200) : null),
    annee: annee ? annee[0] : null,
    realisateur: val(ASPECT_REAL),
    format: val(ASPECT_FORMAT),
  };
  return { fiche: fiche.titre || fiche.annee || fiche.realisateur ? fiche : null, porteLeCode };
}

// Annonces d'un marché, vérifiées une à une : on ne garde que celles qui portent le code
async function annoncesVerifiees(tk: string, code: string, marche: string, langue: string, combien: number) {
  const items = await annoncesEbay(tk, code, marche, langue);
  if (!items.length) return null;
  const details = await Promise.all(items.slice(0, combien).map((it: any) => detailEbay(tk, it, code, marche, langue).catch(() => null)));
  const bonnes = items.slice(0, combien).map((it: any, i: number) => ({ it, d: details[i] })).filter((x) => x.d && x.d.porteLeCode);
  return { items, details, bonnes, marche };
}

async function chercherEbay(code: string): Promise<Resultat | null> {
  const tk = await jetonEbay();
  if (!tk) return null;
  // eBay France d'abord (6 annonces vérifiées), puis les marchés voisins ensemble (3 chacun)
  let res = await annoncesVerifiees(tk, code, 'EBAY_FR', 'fr-FR', 6);
  const premierEssai = res;
  if (!res || !res.bonnes.length) {
    const autres = await Promise.all(MARCHES_VOISINS.map(([m, l]) => annoncesVerifiees(tk, code, m, l, 3).catch(() => null)));
    const verifie = autres.find((x) => x && x.bonnes.length);
    res = verifie || premierEssai || autres.find((x) => x) || null;
  }
  if (!res) return null;
  const incertain = !res.bonnes.length;
  // Aucune annonce ne porte le code : on ne garde que la 1re (la plus pertinente selon eBay), à vérifier
  const retenues = incertain ? [{ it: res.items[0], d: res.details[0] }] : res.bonnes;
  return {
    code, trouve: true, source: 'eBay', pays: res.marche, incertain,
    titre: retenues[0].it.title,
    titres: [...new Set(retenues.map((x: any) => String(x.it.title)))].slice(0, 12) as string[],
    fiches: retenues.map((x: any) => x.d && x.d.fiche).filter(Boolean) as Fiche[],
    marque: null, description: null,
    image: retenues[0].it.image?.imageUrl || null,
  };
}

// ── EAN-DB (ean-db.com) ──
// Base payante à l'unité : seules les recherches qui trouvent un produit sont décomptées.
// Clé dans le secret EANDB_JWT ; sans lui, cette source est simplement ignorée.
// État de la dernière interrogation, renvoyé dans la réponse (champ « eandb ») pour comprendre un échec :
// pas_de_cle / non_interrogee / trouve / inconnu / cle_refusee / erreur_<statut> / injoignable
let etatEandb = 'non_interrogee';
async function chercherEandb(code: string): Promise<Resultat | null> {
  const cle = Deno.env.get('EANDB_JWT');
  if (!cle) { etatEandb = 'pas_de_cle'; return null; }
  const ctrl = new AbortController();
  const minuteur = setTimeout(() => ctrl.abort(), 8000);
  try {
    const rep = await fetch('https://ean-db.com/api/v2/product/' + encodeURIComponent(code), {
      headers: { 'Authorization': 'Bearer ' + cle.trim(), 'Accept': 'application/json' }, signal: ctrl.signal,
    });
    if (!rep.ok) {                            // 404 = inconnu (non décompté), 401/403 = clé refusée
      etatEandb = rep.status === 404 ? 'inconnu' : (rep.status === 401 || rep.status === 403) ? 'cle_refusee' : 'erreur_' + rep.status;
      return null;
    }
    const d = await rep.json().catch(() => ({}));
    const p = d && d.product;
    if (!p) { etatEandb = 'inconnu'; return null; }
    etatEandb = 'trouve';
    // Titres par langue : français d'abord, puis anglais, puis les autres
    const titresObj: Record<string, string> = p.titles || {};
    const langues = ['fr', 'en', ...Object.keys(titresObj).filter((l) => l !== 'fr' && l !== 'en')];
    const titres = [...new Set(langues.map((l) => titresObj[l]).filter((t) => typeof t === 'string' && t.trim()).map((t) => t.trim().slice(0, 200)))];
    if (!titres.length) return null;
    const nom = (o: any) => o && o.titles ? (o.titles.fr || o.titles.en || Object.values(o.titles)[0] || null) : null;
    const categories = (p.categories || []).map(nom).filter(Boolean).join(', ');
    const image = Array.isArray(p.images) && p.images[0] && /^https:\/\//.test(p.images[0].url || '') ? p.images[0].url : null;
    return {
      code, trouve: true, source: 'EAN-DB',
      titre: titres[0], titres, fiches: [],
      marque: nom(p.manufacturer),
      description: categories ? categories.slice(0, 400) : null,
      image,
    };
  } catch {
    etatEandb = 'injoignable';
    return null;
  } finally {
    clearTimeout(minuteur);
  }
}

// ── Recherche web (Brave Search API) ──
// Fait ce qu'on ferait à la main dans un moteur de recherche : chercher le code entre guillemets
// et lire les TITRES des résultats des boutiques qui vendent le DVD (Fnac, Cultura, Leclerc,
// Gibert, Momox…). On ne visite aucun de ces sites : seuls les résultats du moteur sont lus.
// Clé dans le secret BRAVE_SEARCH_KEY ; sans lui, cette source est ignorée.
let etatWeb = 'non_interrogee';
const ENTITES: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', hellip: '…', rsquo: '’', laquo: '«', raquo: '»', eacute: 'é', egrave: 'è', agrave: 'à', ccedil: 'ç' };
const decoder = (s: string) => s.replace(/<[^>]*>/g, '')
  .replace(/&#x([0-9a-f]+);/gi, (_, h) => String.fromCodePoint(parseInt(h, 16)))
  .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
  .replace(/&([a-z]+);/gi, (m, nom) => ENTITES[nom.toLowerCase()] ?? m);
const BOUTIQUES = /(^|\.)(fnac\.com|cultura\.com|e\.leclerc|leclerc|gibert\.com|gibertjoseph\.com|momox-shop\.fr|momox\.fr|rakuten\.(com|fr)|cdiscount\.com|amazon\.(fr|de|co\.uk|it|es|com)|ebay\.(fr|de|co\.uk|it|es|com|be)|dvdfr\.com|leboncoin\.fr|label-emmaus\.co|recyclivre\.com|cinemaparadise\.fr|zavvi\.(fr|com)|blu-ray\.com|bol\.com|jpc\.de|ecranlarge\.com|allocine\.fr)$/i;
// « Le Baltringue DVD - DVD Zone 2 - Achat & prix | fnac » → « Le Baltringue DVD - DVD Zone 2 »
function titreDeResultat(t: string): string {
  return decoder(String(t || ''))
    .replace(/\s*[|–—-]\s*(achat\s*&?\s*prix|prix|neuf\s*&?\s*occasion|achat|en stock)\b.*$/i, '')
    .replace(/\s*[|–—-]\s*(fnac|cultura|e\.?leclerc|leclerc|gibert( joseph)?|momox( shop)?|rakuten|cdiscount|amazon(\.\w+)*|ebay|dvdfr|leboncoin|label emma[üu]s|recyclivre)\b.*$/i, '')
    .replace(/\s{2,}/g, ' ').trim().slice(0, 200);
}
async function chercherWeb(code: string): Promise<Resultat | null> {
  const cle = Deno.env.get('BRAVE_SEARCH_KEY');
  if (!cle) { etatWeb = 'pas_de_cle'; return null; }
  const ctrl = new AbortController();
  const minuteur = setTimeout(() => ctrl.abort(), 8000);
  try {
    const url = 'https://api.search.brave.com/res/v1/web/search?q=' + encodeURIComponent('"' + code + '"')
      + '&country=FR&search_lang=fr&count=20&safesearch=moderate';
    const rep = await fetch(url, { headers: { 'X-Subscription-Token': cle.trim(), 'Accept': 'application/json' }, signal: ctrl.signal });
    if (!rep.ok) { etatWeb = (rep.status === 401 || rep.status === 403) ? 'cle_refusee' : rep.status === 429 ? 'limite' : 'erreur_' + rep.status; return null; }
    const d = await rep.json().catch(() => ({}));
    const resultats: any[] = (d.web && d.web.results) || [];
    const hote = (u: string) => { try { return new URL(u).hostname.replace(/^www\./, ''); } catch { return ''; } };
    // Les boutiques connues d'abord ; sinon, les pages qui citent le code dans leur titre ou leur résumé
    let bons = resultats.filter((r) => BOUTIQUES.test(hote(r.url)));
    if (!bons.length) bons = resultats.filter((r) => String((r.title || '') + ' ' + (r.description || '')).includes(code));
    const titres = [...new Set(bons.map((r) => titreDeResultat(r.title)).filter((t) => t.length >= 2))].slice(0, 12);
    if (!titres.length) { etatWeb = 'inconnu'; return null; }
    etatWeb = 'trouve';
    return {
      code, trouve: true, source: 'Web',
      titre: titres[0], titres, fiches: [],
      marque: null,
      description: [...new Set(bons.map((r) => hote(r.url)))].slice(0, 5).join(', '),   // sites où il a été trouvé
      image: null,
    };
  } catch {
    etatWeb = 'injoignable';
    return null;
  } finally {
    clearTimeout(minuteur);
  }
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
  if (!(await membreConnecte(req))) {
    return new Response(JSON.stringify({ erreur: 'non_connecte' }), { status: 401, headers: { ...CORS, 'Content-Type': 'application/json' } });
  }
  try {
    const { code } = await req.json().catch(() => ({ code: '' }));
    const propre = String(code || '').replace(/\D/g, '');
    if (propre.length < 8 || propre.length > 14) return reponse({ erreur: 'code_invalide' }, 400);
    const deja = cache.get(propre);
    if (deja) return reponse({ ...deja, cache: true });
    if (tropDeRecherches(membreDe.get(req) || '')) return reponse({ erreur: 'trop_de_recherches' }, 429);
    const ebay = await chercherEbay(propre).catch(() => null);
    // eBay sûr : on s'arrête là. Sinon EAN-DB (payant, mais seulement si trouvé), puis l'eBay
    // « incertain » s'il existe, puis UPCitemdb en dernier recours.
    etatEandb = 'non_interrogee'; etatWeb = 'non_interrogee';
    let res = ebay && !ebay.incertain ? ebay : null;
    if (!res) res = await chercherEandb(propre);
    if (!res) res = await chercherWeb(propre);
    if (!res) res = ebay || await chercherUpcitemdb(propre);
    if (!res) return reponse(vide(propre, 'aucune'));
    res = { ...res, eandb: etatEandb, web: etatWeb };
    // On ne garde en mémoire que les vraies réponses (pas les erreurs de quota ou de service)
    // (ni quand EAN-DB n'a pas pu répondre : on réessaiera)
    const eandbEnPanne = /^(cle_refusee|erreur_|injoignable|limite)/.test(etatEandb) || /^(cle_refusee|erreur_|injoignable|limite)/.test(etatWeb);
    if ((!res.erreur || res.erreur === 'code_invalide') && !eandbEnPanne) cache.set(propre, res);
    if (cache.size > 2000) cache.clear();
    return reponse(res);
  } catch (e) {
    return reponse({ erreur: String((e as Error).message || e) }, 500);
  }
});
