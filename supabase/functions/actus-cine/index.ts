// Fonction relais « actus-cine » (Supabase Edge Function)
// -------------------------------------------------------
// Lit les flux RSS publics d'actualité cinéma (Écran Large, AlloCiné, Première) et d'horreur
// (rubrique horreur d'Écran Large, Horreur Québec), et renvoie les articles récents :
// titre, source, date, court résumé, image, lien, thème (« horreur » pour les flux horreur).
// Seuls le titre, quelques lignes et le lien sont repris : l'article se lit sur le site d'origine.
// Les flux sont gardés en mémoire 30 minutes pour ne pas solliciter ces sites à chaque visite.
// Aucune clé n'est nécessaire.
//
// Seuls les membres connectés peuvent l'appeler (option « Verify JWT » activée).
// Installation : voir supabase/2026-12-01_19_actus_cine_installation.md

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, GET, OPTIONS',
};

// cle = le flux ; id = le site affiché (un même site peut avoir plusieurs flux) ;
// theme « horreur » = flux consacré à l'horreur (filtre 🩸 Horreur sur le site)
const SOURCES = [
  { cle: 'ecranlarge', id: 'ecranlarge', nom: 'Écran Large', url: 'https://www.ecranlarge.com/rss', domaine: 'ecranlarge.com', langue: 'fr', theme: null },
  { cle: 'ecranlarge-horreur', id: 'ecranlarge', nom: 'Écran Large', url: 'https://www.ecranlarge.com/films/horreur/feed', domaine: 'ecranlarge.com', langue: 'fr', theme: 'horreur' },
  { cle: 'allocine', id: 'allocine', nom: 'AlloCiné', url: 'https://www.allocine.fr/rss/news.xml', domaine: 'allocine.fr', langue: 'fr', theme: null },
  { cle: 'premiere', id: 'premiere', nom: 'Première', url: 'https://www.premiere.fr/rss.xml', domaine: 'premiere.fr', langue: 'fr', theme: null },
  { cle: 'horreurquebec', id: 'horreurquebec', nom: 'Horreur Québec', url: 'https://www.horreur.quebec/feed/', domaine: 'horreur.quebec', langue: 'fr', theme: 'horreur' },
];
const PAR_SOURCE = 15;            // articles gardés par source
const DUREE_CACHE = 30 * 60 * 1000;
const JOURS_MAX = 14;             // on ne garde que l'actualité récente

type Actu = {
  titre: string; lien: string; date: string; resume: string | null; image: string | null;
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
    const lien = decoder(champ(it, /<link>([\s\S]*?)<\/link>/) || '').trim();
    // Sécurité : lien en https vers le site de la source uniquement
    let ok = false;
    try { const u = new URL(lien); ok = u.protocol === 'https:' && (u.hostname === src.domaine || u.hostname.endsWith('.' + src.domaine)); } catch { ok = false; }
    if (!titre || !ok) continue;
    const descBrute = decoder(decoder(champ(it, /<description>([\s\S]*?)<\/description>/) || ''));
    let date: string | null = null;
    let resume: string | null = null;
    if (src.id === 'premiere') {
      // Pas de vrai résumé dans ce flux (seulement des champs techniques) : titre + date + image
      date = datePremiere(descBrute);
    } else {
      const pd = champ(it, /<pubDate>([\s\S]*?)<\/pubDate>/);
      date = pd ? new Date(pd.trim()).toISOString() : null;
      // WordPress termine souvent le résumé par « [&#8230;] » ou « The post … appeared first on … »
      const texte = sansBalises(descBrute.replace(/<p>\s*(L’article|L'article|The post)[\s\S]*$/i, '').replace(/\[…\]|\[\.\.\.\]/g, ''));
      resume = texte ? couper(texte, 240) : null;
    }
    if (!date || isNaN(new Date(date).getTime())) continue;
    let image = champ(it, /<media:content[^>]*\burl="([^"]+)"/)
      || champ(it, /<enclosure[^>]*\burl="([^"]+)"[^>]*type="image/)
      || champ(descBrute, /<img[^>]*\bsrc="([^"]+)"/);
    if (image && !/^https:\/\//.test(image)) image = null;
    actus.push({ titre: couper(titre, 200), lien, date, resume, image: image ? decoder(image) : null,
      source: src.id, sourceNom: src.nom, langue: src.langue, theme: src.theme });
  }
  // Première ne trie pas toujours son flux : on trie, puis on garde les plus récents
  return actus.sort((a, b) => b.date.localeCompare(a.date)).slice(0, PAR_SOURCE);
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
  const limite = Date.now() - JOURS_MAX * 86400000;
  const actus = [...parLien.values()]
    .filter((a) => new Date(a.date).getTime() >= limite && new Date(a.date).getTime() <= Date.now() + 3600000)
    .sort((a, b) => b.date.localeCompare(a.date))
    .slice(0, 70);
  // On ne remplace le cache que si on a bien reçu quelque chose
  if (actus.length || !cache) cache = { quand: Date.now(), actus };
  return cache.actus;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    const actus = await actualites();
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
