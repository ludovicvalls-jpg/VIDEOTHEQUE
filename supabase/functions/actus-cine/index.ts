// Fonction relais « actus-cine » (Supabase Edge Function)
// -------------------------------------------------------
// Lit les flux RSS publics d'actualité cinéma (Écran Large, AlloCiné, Première, Blu-ray.com)
// et renvoie les articles récents : titre, source, date, court résumé, image, lien.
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

const SOURCES = [
  { id: 'ecranlarge', nom: 'Écran Large', url: 'https://www.ecranlarge.com/rss', domaine: 'ecranlarge.com', langue: 'fr' },
  { id: 'allocine', nom: 'AlloCiné', url: 'https://www.allocine.fr/rss/news.xml', domaine: 'allocine.fr', langue: 'fr' },
  { id: 'premiere', nom: 'Première', url: 'https://www.premiere.fr/rss.xml', domaine: 'premiere.fr', langue: 'fr' },
  { id: 'bluray', nom: 'Blu-ray.com', url: 'https://www.blu-ray.com/rss/newsfeed.xml', domaine: 'blu-ray.com', langue: 'en' },
];
const PAR_SOURCE = 15;            // articles gardés par source
const DUREE_CACHE = 30 * 60 * 1000;
const JOURS_MAX = 14;             // on ne garde que l'actualité récente

type Actu = {
  titre: string; lien: string; date: string; resume: string | null; image: string | null;
  source: string; sourceNom: string; langue: string;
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
      const texte = sansBalises(descBrute.replace(/Read full article at Blu-ray\.com/i, '').replace(/\[…\]|\[\.\.\.\]/g, ''));
      resume = texte ? couper(texte, 240) : null;
    }
    if (!date || isNaN(new Date(date).getTime())) continue;
    let image = champ(it, /<media:content[^>]*\burl="([^"]+)"/)
      || champ(it, /<enclosure[^>]*\burl="([^"]+)"[^>]*type="image/)
      || champ(descBrute, /<img[^>]*\bsrc="([^"]+)"/);
    if (image && !/^https:\/\//.test(image)) image = null;
    actus.push({ titre: couper(titre, 200), lien, date, resume, image: image ? decoder(image) : null,
      source: src.id, sourceNom: src.nom, langue: src.langue });
  }
  // Première ne trie pas toujours son flux : on trie, puis on garde les plus récents
  return actus.sort((a, b) => b.date.localeCompare(a.date)).slice(0, PAR_SOURCE);
}

async function actualites(): Promise<Actu[]> {
  if (cache && Date.now() - cache.quand < DUREE_CACHE) return cache.actus;
  const listes = await Promise.all(SOURCES.map((s) => lireSource(s).catch(() => [])));
  const vus = new Set<string>();
  const limite = Date.now() - JOURS_MAX * 86400000;
  const actus = listes.flat()
    .filter((a) => { if (vus.has(a.lien)) return false; vus.add(a.lien); return true; })
    .filter((a) => new Date(a.date).getTime() >= limite && new Date(a.date).getTime() <= Date.now() + 3600000)
    .sort((a, b) => b.date.localeCompare(a.date))
    .slice(0, 60);
  // On ne remplace le cache que si on a bien reçu quelque chose
  if (actus.length || !cache) cache = { quand: Date.now(), actus };
  return cache.actus;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    const actus = await actualites();
    return new Response(JSON.stringify({ actus, sources: SOURCES.map((s) => ({ id: s.id, nom: s.nom })) }), {
      headers: { ...CORS, 'Content-Type': 'application/json' },
    });
  } catch (e) {
    return new Response(JSON.stringify({ erreur: String((e as Error).message || e) }), {
      status: 500, headers: { ...CORS, 'Content-Type': 'application/json' },
    });
  }
});
