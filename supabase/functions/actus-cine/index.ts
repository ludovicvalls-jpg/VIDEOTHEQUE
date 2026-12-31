// Fonction relais « actus-cine » (Supabase Edge Function)
// -------------------------------------------------------
// Lit les flux RSS publics d'actualité cinéma (Écran Large, Première, Franceinfo),
// de films de patrimoine et de Blu-ray (DVDClassik, DigitalCiné) et d'horreur
// (rubrique horreur d'Écran Large, Horreur Québec, HorreurNews), et renvoie les articles récents :
// titre, source, date, court résumé, lien, thème (« horreur » pour les flux horreur).
// Seuls le titre, quelques lignes et le lien sont repris : l'article se lit sur le site d'origine.
// Aucune photo des sites n'est reprise (droits des photographes et des agences) : l'illustration est
// l'affiche TMDB du film ou de la série dont parle le titre (ou la photo de l'acteur, du réalisateur), quand on la reconnaît sans doute possible
// (voir « Affiches et photos TMDB » plus bas) ; sinon l'actu reste sans image.
// Les flux sont gardés en mémoire 30 minutes pour ne pas solliciter ces sites à chaque visite.
// Aucune clé n'est nécessaire.
//
// Les membres connectés reçoivent toutes les actus ; un visiteur (page d'accueil publique) n'en reçoit que quelques-unes.
// Garder l'option « Verify JWT » activée.
// Installation : voir supabase/2026-12-01_19_actus_cine_installation.md

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, GET, OPTIONS',
};

// « Verify JWT » ne suffit pas : la clé publique (anon) du site est elle aussi un JWT valide,
// on vérifie donc que le jeton est celui d'un membre connecté avant de donner la liste complète.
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

// cle = le flux ; id = le site affiché (un même site peut avoir plusieurs flux) ;
// theme « horreur » = flux consacré à l'horreur (filtre 🩸 Horreur sur le site)
// jours = durée de garde propre à un flux (sinon JOURS_MAX)
const SOURCES: { cle: string; id: string; nom: string; url: string; domaine: string; langue: string; theme: string | null; jours?: number }[] = [
  { cle: 'ecranlarge', id: 'ecranlarge', nom: 'Écran Large', url: 'https://www.ecranlarge.com/rss', domaine: 'ecranlarge.com', langue: 'fr', theme: null },
  { cle: 'ecranlarge-horreur', id: 'ecranlarge', nom: 'Écran Large', url: 'https://www.ecranlarge.com/films/horreur/feed', domaine: 'ecranlarge.com', langue: 'fr', theme: 'horreur' },
  { cle: 'premiere', id: 'premiere', nom: 'Première', url: 'https://www.premiere.fr/rss.xml', domaine: 'premiere.fr', langue: 'fr', theme: null },
  { cle: 'franceinfo', id: 'franceinfo', nom: 'Franceinfo', url: 'https://www.francetvinfo.fr/culture/cinema.rss', domaine: 'franceinfo.fr', langue: 'fr', theme: null },
  { cle: 'dvdclassik', id: 'dvdclassik', nom: 'DVDClassik', url: 'https://www.dvdclassik.com/feed', domaine: 'dvdclassik.com', langue: 'fr', theme: null },
  // Rubrique 4K / Blu-ray / DVD seulement (un article tous les 8 à 10 jours : gardé plus longtemps que les autres)
  { cle: 'digitalcine', id: 'digitalcine', nom: 'DigitalCiné', url: 'https://digitalcine.fr/4k-bluray-dvd/feed/', domaine: 'digitalcine.fr', langue: 'fr', theme: null, jours: 45 },
  { cle: 'horreurquebec', id: 'horreurquebec', nom: 'Horreur Québec', url: 'https://www.horreur.quebec/feed/', domaine: 'horreur.quebec', langue: 'fr', theme: 'horreur' },
  { cle: 'horreurnews', id: 'horreurnews', nom: 'HorreurNews', url: 'https://horreurnews.com/feed/', domaine: 'horreurnews.com', langue: 'fr', theme: 'horreur' },
];
const PAR_SOURCE = 15;            // articles gardés par source
const DUREE_CACHE = 30 * 60 * 1000;
const JOURS_MAX = 14;             // on ne garde que l'actualité récente
// Jamais repris : jeux-concours (toutes sources) et simples fiches de films (DigitalCiné)
const EXCLUS_TITRE = /\bjeux?[ -]concours\b|^\s*concours\b|^\s*fiche film\b/i;
const EXCLUS_LIEN = /\/(?:jeux-concours|fiches-films)\//i;

type Actu = {
  titre: string; lien: string; date: string; resume: string | null;
  affiche?: string; fond?: string | null; film?: string; type?: 'oeuvre' | 'personne'; // affiche TMDB du film (ou photo de la personne) reconnu dans le titre
  source: string; sourceNom: string; langue: string; theme: string | null;
};

let cache: { quand: number; actus: Actu[] } | null = null;

// Entités HTML courantes + numériques
const ENTITES: Record<string, string> = {
  amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ', hellip: '…', rsquo: '’', lsquo: '‘',
  rdquo: '”', ldquo: '“', laquo: '«', raquo: '»', eacute: 'é', egrave: 'è', ecirc: 'ê', agrave: 'à',
  ccedil: 'ç', ocirc: 'ô', icirc: 'î', ucirc: 'û', ugrave: 'ù', oelig: 'œ', ndash: '–', mdash: '—',
};
function decoder(s: string): string {
  return s.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1')
    .replace(/&#x([0-9a-f]+);/gi, (_, h) => String.fromCodePoint(parseInt(h, 16)))
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
    .replace(/&([a-z]+);/gi, (m, nom) => ENTITES[nom.toLowerCase()] ?? m);
}
const sansBalises = (s: string) => s.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ').trim();
function couper(s: string, max: number): string {
  if (s.length <= max) return s;
  const c = s.slice(0, max);
  return c.slice(0, Math.max(c.lastIndexOf(' '), max - 20)).replace(/[\s,;:.–-]+$/, '') + '…';
}
const champ = (bloc: string, re: RegExp) => { const m = bloc.match(re); return m ? m[1] : null; };

// Première : la date d'origine du flux est fausse, la vraie est dans le texte (« lun 30/11/2026 - 15:00 »)
function datePremiere(desc: string): string | null {
  const m = desc.match(/Date de publication<\/div>\s*<div>\s*\S+\s+(\d{2})\/(\d{2})\/(\d{4})\s*-\s*(\d{2}):(\d{2})/);
  if (!m) return null;
  // Heure de Paris : on l'interprète comme UTC+1 (décalage d'une heure en été, sans importance ici)
  return new Date(`${m[3]}-${m[2]}-${m[1]}T${m[4]}:${m[5]}:00+01:00`).toISOString();
}

async function lireSource(src: typeof SOURCES[number]): Promise<Actu[]> {
  const rep = await fetch(src.url, { headers: { 'User-Agent': 'MaVideotheque/1.0 (lecteur RSS)' } });
  if (!rep.ok) return [];
  const xml = await rep.text();
  const items = (xml.match(/<item[\s>][\s\S]*?<\/item>/g) || []).slice(0, src.id === 'premiere' ? 40 : PAR_SOURCE * 2);
  const actus: Actu[] = [];
  for (const it of items) {
    const titre = sansBalises(decoder(champ(it, /<title>([\s\S]*?)<\/title>/) || ''));
    const lien = decoder(champ(it, /<link>([\s\S]*?)<\/link>/) || '').trim().replace(/#xtor=.*$/, ''); // sans le suivi publicitaire de Franceinfo
    // Sécurité : lien en https vers le site de la source uniquement
    let ok = false;
    try { const u = new URL(lien); ok = u.protocol === 'https:' && (u.hostname === src.domaine || u.hostname.endsWith('.' + src.domaine)); } catch { ok = false; }
    if (!titre || !ok || EXCLUS_TITRE.test(titre) || EXCLUS_LIEN.test(lien)) continue;
    const descBrute = decoder(decoder(champ(it, /<description>([\s\S]*?)<\/description>/) || ''));
    let date: string | null = null;
    let resume: string | null = null;
    if (src.id === 'premiere') {
      // Pas de vrai résumé dans ce flux (seulement des champs techniques) : titre + date
      date = datePremiere(descBrute);
    } else {
      const pd = champ(it, /<pubDate>([\s\S]*?)<\/pubDate>/);
      date = pd ? new Date(pd.trim()).toISOString() : null;
      // WordPress termine souvent le résumé par « [&#8230;] » ou « The post … appeared first on … »
      // (dans un <p> ou juste après, comme chez HorreurNews : toujours suivi d'un lien)
      const texte = sansBalises(descBrute.replace(/(?:<p>\s*)?(?:L’article|L'article|The post)\s+<a[\s\S]*$/i, '').replace(/\[…\]|\[\.\.\.\]/g, ''));
      resume = texte ? couper(texte, 240) : null;
    }
    if (!date || isNaN(new Date(date).getTime())) continue;
    actus.push({ titre: couper(titre, 200), lien, date, resume,
      source: src.id, sourceNom: src.nom, langue: src.langue, theme: src.theme });
  }
  // Première ne trie pas toujours son flux : on trie, puis on garde les plus récents
  return actus.sort((a, b) => b.date.localeCompare(a.date)).slice(0, PAR_SOURCE);
}

// ── Affiches et photos TMDB ──
// On cherche dans le titre de l'article un film, une série ou une personne (acteur, réalisateur) :
//   1. texte entre guillemets « » ou “ ” qui commence par une majuscule (« Alien » : …) ;
//   2. début du titre avant « : » (« Interstellar sur Arte : … », « Avengers : Doomsday – … ») ;
//      « A + B » / « A vs B » au début donnent A et B ;
//   3. texte entre parenthèses (« Inde Navarrette (Obsession) ») ;
//   4. suites de mots en majuscule (« Dans Avengers Doomsday, … », « Timothée Chalamet va … »).
// Les trois premiers sont des indices « forts », le dernier « faible » (plus exigeant).
// Un film ou une série n'est gardé que si son titre (français ou original) est EXACTEMENT celui
// trouvé, ou (indice fort seulement) commence par lui suivi de « : » (« Narnia » → « Narnia : Le
// neveu du magicien »), et s'il est assez connu (homonymes obscurs écartés, documentaires exclus
// pour ce second cas). Une personne : nom exactement trouvé, au moins deux mots ; si un nom est à
// la fois une personne et une œuvre (« Sigourney Weaver »), la plus populaire l'emporte.
// Un film reconnu passe avant une personne. Tolérances : nom d'une personne mal orthographié (une ou deux lettres),
// « Sonic » → « Sonic, le film », film trouvé par un autre de ses titres s'il est le seul résultat. Sinon aucune image : mieux vaut une actu sans image
// qu'une image fausse. Plusieurs œuvres du même titre : la plus populaire en ce moment (l'actu).
// Clé TMDB : secret TMDB_KEY si présent, sinon la clé publique déjà présente dans le site.
const TMDB_KEY = Deno.env.get('TMDB_KEY') || '3f13274151b3f137a6559b399bbf80aa';
type Illustration = { affiche: string; fond: string | null; film: string; type: 'oeuvre' | 'personne' };
type Resultat = { illu: Illustration; pop: number; votes: number; recent?: boolean };
type Trouvailles = { exacte: Resultat | null; prefixe: Resultat | null; personne: Resultat | null };
const trouvaillesTitres = new Map<string, Trouvailles>(); // candidat normalisé -> ce que TMDB a donné
const normal = (s: string) => s.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase()
  .replace(/[’'`]/g, "'").replace(/&/g, ' et ').replace(/[^a-z0-9']+/g, ' ').trim();
const CHAINES = /\s+(?:sur|ce soir sur|dimanche sur|en streaming sur)\s+(?:arte|france\s?\d|tf1|tmc|tfx|m6|w9|6ter|c8|cstar|nrj\s?12|rmc\s?story|gulli|canal\s?\+?|netflix|prime\s?video|amazon\s?prime(?:\s?video)?|disney\s?\+|ocs|max|apple\s?tv\s?\+?|paramount\s?\+|mycanal|france\.tv)\s*$/i;
// Débuts de titre journalistiques qui ne sont pas des œuvres (« Bonne nouvelle : … »)
const ACCROCHES = /^(?:bonne|mauvaise|grosse|triste) nouvelle|^(?:c'est )?officiel|^rumeur|^alerte|^urgent|^bilan|^sondage|^quiz|^top \d+|^classement|^box[ -]office|^affaire |^d[ée]c[èe]s |^mort de |^hommage|^festival |^smart tv|^tv |^bon plan|^promo|^exclu/i;
// Mots en majuscule qui ouvrent souvent une phrase sans faire partie d'un nom
const MOTS_DEBUT = new Set(['dans', 'pour', 'avec', 'sans', 'quand', 'pourquoi', 'comment', 'apres', 'avant', 'selon', 'chez', 'depuis', 'pendant', 'le', 'la', 'les', 'un', 'une', 'des', 'ce', 'cette', 'ces', 'son', 'sa', 'ses', 'mon', 'ma', 'mes', 'si', 'et', 'ou', 'mais', 'enfin', 'encore', 'deja', 'oui', 'non', 'exclu', 'critique', 'video', 'bande', 'affaire', 'deces', 'mort', 'hommage', 'festival', 'box', 'top', 'netflix', 'disney', 'marvel', 'dc', 'warner', 'universal', 'paramount', 'amazon', 'apple', 'hbo', 'sony', 'hollywood', 'oscars', 'cesar', 'cannes', 'tv', 'smart', 'bonne', 'mauvaise']);
const MAJ = /^[A-ZÀ-ÖØ-Þ][\p{L}\p{M}’'.\-]*$/u;
// annee : film de cette année-là (à un an près) ; film : titre de film sûr, mais ambigu si plusieurs films le portent
// real : réalisateur cité avec le film (départage les homonymes) ; appoint : ne sert que si rien d'autre n'est reconnu
type Candidat = { texte: string; fort: boolean; annee?: number; film?: boolean; real?: string; appoint?: boolean };
const cleCandidat = (c: Candidat) => normal(c.texte) + (c.annee ? '|' + c.annee : '') + (c.film ? '|film' + (c.real ? ':' + normal(c.real) : '') : '') + (c.fort ? '|fort' : '');
// Petits mots qui peuvent être en minuscule au milieu d'un titre ou d'un nom
const LIAISONS = new Set(['de', 'des', 'du', 'la', 'le', 'les', 'of', 'the', 'and', 'et', 'a', 'à', "d'", "l'", 'on', 'in', 'at', 'to', 'for', 'from', 'with', 'van', 'von', 'der', 'del', 'di']);
function candidats(titre: string): Candidat[] {
  const t = titre.replace(/\[[^\]]*\]/g, ' ').replace(/^\s*(?:exclu(?:sif)?|critique|test|vid[ée]o|interview|box-office)\s*[.:!-]\s*/i, '').trim();
  const out: Candidat[] = [];
  const ajouter = (s: string, fort: boolean) => {
    s = s.replace(/^[\s"«“(]+|[\s"»”.!?,;)]+$/g, '').replace(CHAINES, '').replace(/\s+saison\s+\d+$/i, '').trim();
    if (!/[a-zà-ÿ].*[a-zà-ÿ]/i.test(s) || s.length < 2 || s.length > 70 || s.split(/\s+/).length > 10 || ACCROCHES.test(s)) return;
    if (!out.some((x) => normal(x.texte) === normal(s))) out.push({ texte: s, fort });
  };
  // Guillemets « » et “ ” seulement : les guillemets droits " " servent surtout aux citations
  for (const m of t.matchAll(/[«“]\s*([^«»“”"]{2,80}?)\s*[»”]/g)) if (MAJ.test(m[1].trim().split(/\s+/)[0])) ajouter(m[1], true);
  const tete = t.split(/\s+[–—]\s+|\s+-\s+/)[0];
  const parties = tete.split(/\s+:\s+/);
  if (parties.length > 1) {
    if (parties[1].split(/\s+/).length <= 4) ajouter(parties[0] + ' : ' + parties[1], true); // « Avengers : Doomsday »
    ajouter(parties[0], true);
    const morceaux = parties[0].split(/\s+(?:\+|vs\.?|VS|et|&)\s+/);
    if (morceaux.length > 1) morceaux.forEach((m) => ajouter(m, true));
    // Fin du début de titre en majuscule : « Après le cauchemar Together : … » → « Together ».
    // Les petits mots (the, de…) comptent dans la suite : « I Am the River » ne donne pas « River ».
    const mots = parties[0].split(/\s+/);
    let n = 0;
    while (n < mots.length && (MAJ.test(mots[mots.length - 1 - n]) || (n > 0 && LIAISONS.has(mots[mots.length - 1 - n].toLowerCase()))
      || (n === 0 && /^\d{1,2}$/.test(mots[mots.length - 1])))) n++;
    while (n && LIAISONS.has(mots[mots.length - n].toLowerCase())) n--;
    // … précédée d'un mot ordinaire en minuscule (pas d'une virgule : « The Gangster, The Cop, The Devil »)
    const avant = mots[mots.length - 1 - n] || '';
    if (n && n < mots.length && n <= 4 && /^\p{Ll}[\p{L}’']*$/u.test(avant) && !(n === 1 && /^\d+$/.test(mots[mots.length - 1]))) ajouter(mots.slice(-n).join(' '), true);
  }
  // « Astérix – le secret de la potion magique : … » : le tiret fait partie du titre
  const avantDeuxPoints = t.split(/\s+:\s+/)[0];
  if (t.includes(' : ') && /\s[–—-]\s/.test(avantDeuxPoints)) ajouter(avantDeuxPoints.replace(/\s+[–—-]\s+/g, ' : '), true);
  // Majuscule exigée : « à (re)voir » n'est pas un titre
  for (const m of t.matchAll(/\(([^()]{2,60})\)/g)) if (MAJ.test(m[1].trim().split(/\s+/)[0])) ajouter(m[1], true);
  // Suites de mots en majuscule (2 à 5 mots), coupées par la ponctuation ; les petits mots
  // (des, de, du, la, of, the…) en minuscule restent dans la suite : « Pirates des Caraïbes ».
  // On essaie aussi les morceaux sans ces petits mots : « Omar Sy et Hugo Gélin » → Omar Sy, Hugo Gélin.
  let suite: string[] = [];
  const finir = () => {
    while (suite.length && LIAISONS.has(suite[suite.length - 1])) suite.pop();
    while (suite.length && MOTS_DEBUT.has(normal(suite[0]))) suite.shift();
    if (suite.filter((m) => !LIAISONS.has(m)).length >= 2 && suite.length <= 6) ajouter(suite.join(' '), false);
    if (suite.some((m) => LIAISONS.has(m))) {
      let morceau: string[] = [];
      for (const m of [...suite, 'de']) {
        if (!LIAISONS.has(m)) { morceau.push(m); continue; }
        if (morceau.length >= 2) ajouter(morceau.join(' '), false);
        morceau = [];
      }
    }
    suite = [];
  };
  let precedent = '';
  for (const brut of t.split(/\s+/)) {
    const mot = brut.replace(/^[«“"(]+/, '');
    const coupe = /[,:;!?»”")]$/.test(mot) || /\.\.\.$|…$/.test(mot);
    const propre = mot.replace(/[,:;!?»”")…]+$/, '').replace(/\.\.\.$/, '');
    // « la série d’Aaron Sorkin » : le nom commence après l'apostrophe (« Jeanne d’Arc » est essayé aussi)
    const elision = propre.match(/^(?:d|l|qu|n|s|j)['’](\p{Lu}.*)$/u);
    // « cette star d’Harry Potter » : l'œuvre ne fait que présenter quelqu'un (voir le dernier recours plus bas)
    const presente = /^(?:réalisat|créat|act|star|scénariste)/i.test(precedent);
    precedent = mot;
    if (elision && presente) finir();
    else if (elision) {
      if (suite.length) ajouter([...suite, propre].join(' '), false);
      finir();
      suite.push(elision[1]);
    } else if (MAJ.test(propre) || (suite.length && (/^\d{1,2}$/.test(propre) || LIAISONS.has(propre.toLowerCase())))) suite.push(propre);
    else finir();
    if (coupe) finir();
  }
  finir();
  // En dernier recours, l'œuvre qui sert à présenter quelqu'un : « le réalisateur de Nosferatu … »
  const liste: Candidat[] = out.slice(0, 10);
  const m = t.match(/(?:réalisat(?:eur|rice)|créat(?:eur|rice)|act(?:eur|rice)|stars?|scénariste|suite|remake|casting)\s+(?:de\s+|d['’])(\p{Lu}[\p{L}\p{M}’'-]+(?:\s+\p{Lu}[\p{L}\p{M}’'-]+)*)/u);
  if (m && !MOTS_DEBUT.has(normal(m[1])) && !liste.some((x) => normal(x.texte) === normal(m[1]))) liste.push({ texte: m[1], fort: false, appoint: true });
  return liste;
}
// Indices d'une actu, selon la façon dont le site écrit ses titres
function indicesDe(a: Actu): Candidat[] {
  let m: RegExpMatchArray | null;
  // Franceinfo met les titres de films entre guillemets droits
  if (a.source === 'franceinfo') return candidats(a.titre.replace(/"\s*([^"]{2,80}?)\s*"/g, '« $1 »'));
  // « La Clepsydre (1973) en Blu-ray chez Malavida »
  if (a.source === 'digitalcine') {
    m = a.titre.match(/^(.+?)\s+\((\d{4})\)/);
    return m ? [{ texte: m[1], fort: true, annee: Number(m[2]) }] : [];
  }
  // « Critique de film : Titre de Réalisateur », « Tests Blu-Ray : Titre - Éditeur », « Cinéma : Titre »
  if (a.source === 'dvdclassik' && (m = a.titre.match(/^([^:]{3,40}?)\s*:\s+(.+)$/))) {
    if (!/^critique/i.test(m[1])) return [{ texte: m[2].split(/\s+-\s+/)[0], fort: true, film: true }];
    const c = m[2].match(/^(.+)\s+(?:de\s+|d['’])(\p{Lu}\S*\s+.+)$/u) || m[2].match(/^(.+)\s+(?:de\s+|d['’])(\p{Lu}\S*)$/u);
    return c ? [{ texte: c[1], fort: true, film: true, real: c[2] }, { texte: c[2], fort: true }] : [{ texte: m[2], fort: true, film: true }];
  }
  return candidats(a.titre);
}
// Nombre de lettres à changer pour passer d'un nom à l'autre
function ecartNoms(a: string, b: string): number {
  let l = Array.from({ length: b.length + 1 }, (_, j) => j);
  for (let i = 1; i <= a.length; i++) {
    const n = [i];
    for (let j = 1; j <= b.length; j++) n[j] = Math.min(l[j] + 1, n[j - 1] + 1, l[j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
    l = n;
  }
  return l[b.length];
}
async function tmdbChercher(c: Candidat): Promise<Trouvailles | undefined> {
  const cand = c.texte;
  const ctrl = new AbortController();
  const minuteur = setTimeout(() => ctrl.abort(), 5000);
  try {
    const lire = async (quoi: 'multi' | 'person', texte: string): Promise<any[] | undefined> => {
      const rep = await fetch('https://api.themoviedb.org/3/search/' + quoi + '?api_key=' + TMDB_KEY + '&language=fr-FR&include_adult=false&query=' + encodeURIComponent(texte), { signal: ctrl.signal });
      return rep.ok ? (await rep.json()).results || [] : undefined;
    };
    const cle = normal(cand);
    const res = await lire('multi', cand);
    if (!res) return undefined;                          // échec : on réessaiera plus tard
    // Titres en alphabet latin seulement : « 응답하라 1994 », une fois nettoyé, deviendrait « 1994 »
    const noms = (r: any) => ([r.title, r.name, r.original_title, r.original_name].filter(Boolean) as string[])
      .filter((x) => !/[^\u0000-\u024F\u2000-\u206F]/.test(x));
    const plusPopulaire = (l: any[]) => l.sort((a, b) => (b.popularity || 0) - (a.popularity || 0))[0];
    const oeuvre = (r: any): Resultat | null => r ? {
      illu: { affiche: 'https://image.tmdb.org/t/p/w185' + r.poster_path,
        fond: r.backdrop_path ? 'https://image.tmdb.org/t/p/w780' + r.backdrop_path : null, film: r.title || r.name, type: 'oeuvre' },
      pop: r.popularity || 0, votes: r.vote_count || 0,
      // sans date : annoncé, pas encore daté (« The Way of the Wind » de Terrence Malick)
      recent: String(r.release_date || r.first_air_date || '9999') >= new Date(Date.now() - 2 * 365 * 864e5).toISOString().slice(0, 10) } : null;
    const oeuvres = res.filter((r: any) => (r.media_type === 'movie' || r.media_type === 'tv') && r.poster_path);
    let exactes = oeuvres.filter((r: any) => noms(r).some((x) => normal(x) === cle));
    if (c.annee) exactes = exactes.filter((r: any) => r.media_type === 'movie' && Math.abs(Number(String(r.release_date || '').slice(0, 4)) - c.annee!) <= 1);
    if (c.film) {
      // Film de patrimoine sans année connue : si plusieurs films portent ce titre, on ne devine pas,
      // sauf si l'un d'eux est parmi les films connus du réalisateur cité
      exactes = exactes.filter((r: any) => r.media_type === 'movie');
      if (exactes.filter((r: any) => (r.vote_count || 0) >= 3).length > 1) {
        const gens = c.real ? await lire('person', c.real) || [] : [];
        const siens = gens.filter((g: any) => normal(g.name || '') === normal(c.real!)).flatMap((g: any) => g.known_for || []).map((x: any) => x.id);
        exactes = exactes.filter((r: any) => siens.includes(r.id));
      }
    }
    // Un seul résultat pour ce titre précis : TMDB l'a trouvé par un autre de ses titres (« Wolf Creek 3 » →
    // « Wolf Creek: Legacy », « La Ballade de Gregorio Cortez » → « The Ballad of… »). Il doit partager un vrai mot
    // du titre, et être de la bonne année, ou tout récent.
    if (!exactes.length && c.fort && !c.film && cle.includes(' ') && res.length === 1 && oeuvres.length === 1) {
      const r = oeuvres[0], mots = cle.split(' ').filter((x) => x.length >= 4);
      const commun = noms(r).some((x) => normal(x).split(' ').filter((y) => mots.includes(y)).length >= Math.min(2, mots.length));
      const an = Number(String(r.release_date || r.first_air_date || '').slice(0, 4));
      if (mots.length && commun && (c.annee ? Math.abs(an - c.annee) <= 1 : an >= new Date().getFullYear() - 1)) exactes = [r];
    }
    const exacte = oeuvre(plusPopulaire(exactes));
    // « Narnia » pour « Narnia : Le neveu du magicien » (sans les documentaires, talk-shows, infos)
    let prefixe = !c.annee && !c.film && cle.split(' ').length <= 4 ? oeuvre(plusPopulaire(oeuvres.filter((r: any) =>
      !(r.genre_ids || []).some((g: number) => g === 99 || g === 10767 || g === 10763)
      && noms(r).some((x) => /\s*:\s*/.test(x) && normal(x.split(/\s*:\s*/)[0]) === cle)))) : null;
    // « Sonic » pour « Sonic, le film », « Sonic 2, le film » : le plus vu de la série de films
    if (!prefixe && c.fort && !c.annee && !c.film && cle.length >= 4) {
      const suite = oeuvres.filter((r: any) => r.media_type === 'movie' && (r.vote_count || 0) >= 300 && noms(r).some((x) =>
        normal(x).startsWith(cle + ' ') && /^(?:\d{1,2} )?(?:le film|the movie)$|^\d{1,2}$/.test(normal(x).slice(cle.length + 1))));
      prefixe = oeuvre(suite.sort((a: any, b: any) => b.vote_count - a.vote_count)[0]);
    }
    const metier = (r: any) => ['Acting', 'Directing', 'Writing', 'Production'].includes(r.known_for_department);
    const latin = (x: string) => !/[^\u0000-ɏ -⁯]/.test(x);
    const gens = res.filter((r: any) => r.media_type === 'person');
    let p = cle.includes(' ') ? plusPopulaire(gens.filter((r: any) => r.profile_path && normal(r.name || '') === cle && metier(r))) : null;
    // Nom seulement en japonais, coréen… sur TMDB (« 岸本斉史 » pour Masashi Kishimoto) : impossible à comparer,
    // accepté seulement si c'est la SEULE personne trouvée pour ce nom complet
    if (!p && cle.includes(' ') && gens.length === 1 && gens[0].profile_path && !latin(gens[0].name || '') && metier(gens[0])) p = gens[0];
    // Nom mal orthographié dans l'article (« Terence Malick ») : rien trouvé, on cherche par le nom puis le prénom,
    // et on accepte une lettre d'écart (deux pour un nom long), pour quelqu'un d'assez connu
    const parts = cle.split(' ');
    if (!p && !res.length && parts.length === 2 && parts.every((x) => /^[a-z']{4,}$/.test(x))) {
      for (const mot of [parts[1], parts[0]]) {
        const proches = (await lire('person', mot) || []).filter((g: any) => g.profile_path && (g.popularity || 0) >= 1 && metier(g)
          && ecartNoms(normal(g.name || ''), cle) <= (cle.length >= 12 ? 2 : 1));
        if (proches.length) { p = plusPopulaire(proches); break; }
      }
    }
    const personne: Resultat | null = p ? {
      illu: { affiche: 'https://image.tmdb.org/t/p/w185' + p.profile_path, fond: null, film: latin(p.name || '') ? p.name : cand, type: 'personne' },
      pop: p.popularity || 0, votes: 0 } : null;
    return { exacte, prefixe, personne };
  } catch {
    return undefined;
  } finally {
    clearTimeout(minuteur);
  }
}
// Ce qu'un candidat donne, selon la force de l'indice (les homonymes obscurs sont écartés)
function illustrationDe(c: Candidat, t: Trouvailles): { oeuvre: Illustration | null; personne: Illustration | null } {
  // Une œuvre récente ou à venir (celle dont on parle) n'a pas encore beaucoup de votes : acceptée si l'indice est fort
  const connue = (r: Resultat | null, pop: number, votes: number, recente = false) => !!r && (r.pop >= pop || r.votes >= votes || (recente && !!r.recent && r.pop >= 0.5));
  let o: Resultat | null = null;
  if (c.annee) o = t.exacte;                            // titre et année identiques : sûr, même peu connu
  else if (c.fort) o = connue(t.exacte, 2, 30, true) ? t.exacte : connue(t.prefixe, 5, 100) ? t.prefixe : null;
  // Indice faible : seulement une œuvre très connue (« … le réalisateur de Pirates des Caraïbes »)
  else o = connue(t.exacte, 8, 300) ? t.exacte : connue(t.prefixe, 15, 3000) ? t.prefixe : null;
  // Nom donné par le site comme réalisateur du film critiqué : sûr, même peu connu
  const p = t.personne && t.personne.pop >= (c.fort ? 0.3 : 0.8) ? t.personne : null;
  if (o && p && p.pop >= o.pop) o = null;               // « Sigourney Weaver » : la personne, pas le documentaire
  return { oeuvre: o ? o.illu : null, personne: p ? p.illu : null };
}
async function completerAffiches(actus: Actu[]) {
  const aChercher: Candidat[] = [];
  for (const a of actus) for (const c of indicesDe(a)) {
    const k = cleCandidat(c);
    if (normal(c.texte) && !trouvaillesTitres.has(k) && !aChercher.some((x) => cleCandidat(x) === k)) aChercher.push(c);
  }
  const limite = Date.now() + 9000;   // on ne fait pas attendre la réponse plus de 9 s
  let i = 0;
  const rates = new Set<Candidat>();
  const ouvrier = async () => {
    while (i < aChercher.length && Date.now() < limite) {
      const c = aChercher[i++];
      const r = await tmdbChercher(c);
      if (r !== undefined) trouvaillesTitres.set(cleCandidat(c), r);
      // TMDB débordé ou trop lent : un second essai en fin de liste, sinon l'actu resterait 30 min sans image
      else if (!rates.has(c)) { rates.add(c); aChercher.push(c); await new Promise((ok) => setTimeout(ok, 300)); }
    }
  };
  await Promise.all(Array.from({ length: 8 }, ouvrier)); // 8 recherches à la fois
  for (const a of actus) {
    const voir = (appoint: boolean) => indicesDe(a).filter((c) => !!c.appoint === appoint)
      .map((c) => { const t = trouvaillesTitres.get(cleCandidat(c)); return t ? illustrationDe(c, t) : null; })
      .filter(Boolean) as { oeuvre: Illustration | null; personne: Illustration | null }[];
    const l = voir(false);
    const choix = l.map((x) => x.oeuvre).find(Boolean) || l.map((x) => x.personne).find(Boolean) || voir(true).map((x) => x.oeuvre).find(Boolean);
    if (choix) Object.assign(a, choix);
  }
  if (trouvaillesTitres.size > 3000) trouvaillesTitres.clear();   // garde la mémoire raisonnable
}

async function actualites(): Promise<Actu[]> {
  if (cache && Date.now() - cache.quand < DUREE_CACHE) return cache.actus;
  const listes = await Promise.all(SOURCES.map((s) => lireSource(s).catch(() => [])));
  // Un même article peut venir de deux flux (Écran Large général + rubrique horreur) :
  // on n'en garde qu'un, en gardant le thème « horreur » s'il l'a dans l'un des deux
  const parLien = new Map<string, Actu>();
  for (const a of listes.flat()) {
    const deja = parLien.get(a.lien);
    if (!deja) parLien.set(a.lien, a);
    else if (!deja.theme && a.theme) deja.theme = a.theme;
  }
  const jours = new Map(SOURCES.map((s) => [s.id, s.jours || JOURS_MAX]));
  const limite = (a: Actu) => Date.now() - (jours.get(a.source) || JOURS_MAX) * 86400000;
  const actus = [...parLien.values()]
    .filter((a) => new Date(a.date).getTime() >= limite(a) && new Date(a.date).getTime() <= Date.now() + 3600000)
    .sort((a, b) => b.date.localeCompare(a.date))
    .slice(0, 110);
  await completerAffiches(actus).catch(() => {}); // affiches TMDB des films reconnus (sans bloquer)
  // On ne remplace le cache que si on a bien reçu quelque chose
  if (actus.length || !cache) cache = { quand: Date.now(), actus };
  return cache.actus;
}

// Vitrine publique : NB_VISITEUR actus récentes et illustrées, 2 par site au plus, sans l'horreur
const NB_VISITEUR = 6;
function pourVisiteur(actus: Actu[]): Actu[] {
  const parSite: Record<string, number> = {};
  const films = new Set<string>();   // pas deux fois la même affiche
  return actus.filter((a) => {
    if (a.theme || !a.affiche || films.has(a.affiche) || (parSite[a.source] || 0) >= 2) return false;
    films.add(a.affiche);
    parSite[a.source] = (parSite[a.source] || 0) + 1;
    return true;
  }).slice(0, NB_VISITEUR);
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    const membre = await membreConnecte(req);
    const toutes = await actualites();
    const actus = membre ? toutes : pourVisiteur(toutes);
    const sources = [...new Map(SOURCES.map((s) => [s.id, { id: s.id, nom: s.nom }])).values()];
    return new Response(JSON.stringify({ actus, sources }), {
      headers: { ...CORS, 'Content-Type': 'application/json' },
    });
  } catch (e) {
    return new Response(JSON.stringify({ erreur: String((e as Error).message || e) }), {
      status: 500, headers: { ...CORS, 'Content-Type': 'application/json' },
    });
  }
});
