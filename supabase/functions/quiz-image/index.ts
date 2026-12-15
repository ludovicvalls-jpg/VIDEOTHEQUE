// Fonction « quiz-image » (Supabase Edge Function)
// ------------------------------------------------
// Saison « Affiches mystère » du quiz du jour (script supabase/2026-12-15_39_quiz_saison_affiches.sql).
// Renvoie l'affiche du jour en mosaïque 4 × 4 : seules les cases déjà dévoilées sont dessinées,
// les autres restent noires. Le site ne reçoit jamais l'adresse de l'affiche entière pendant la partie :
// sinon n'importe qui pourrait l'ouvrir en grand ou la chercher sur Internet.
//
// Le nombre de cases visibles est décidé par la base (quiz_mosaique : heure de départ enregistrée,
// une case de plus toutes les 4 s), jamais par le navigateur.
// Corps JSON facultatif : {essai: true} = partie d'essai d'un admin (quiz_mosaique_essai).
//
// Secrets utilisés (déjà présents dans toute Edge Function) : SUPABASE_URL, SUPABASE_ANON_KEY,
// SUPABASE_SERVICE_ROLE_KEY. Déploiement à la main depuis le tableau de bord Supabase
// (Edge Functions → Deploy a new function → « quiz-image », coller ce fichier).

import { Image } from 'https://deno.land/x/imagescript@1.3.0/mod.ts';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Access-Control-Expose-Headers': 'x-quiz-tuiles, x-quiz-cote',
};

const URL_SB = Deno.env.get('SUPABASE_URL') || '';
const ANON = Deno.env.get('SUPABASE_ANON_KEY') || '';
const SERVICE = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') || '';

// « Verify JWT » ne suffit pas (la clé anon est aussi un JWT valide) : on demande qui est connecté
async function membreConnecte(req: Request): Promise<string | null> {
  const auth = req.headers.get('Authorization') || '';
  if (!auth.startsWith('Bearer ') || !URL_SB || !ANON) return null;
  try {
    const rep = await fetch(URL_SB + '/auth/v1/user', { headers: { Authorization: auth, apikey: ANON } });
    if (!rep.ok) return null;
    const u = await rep.json();
    return u && u.id ? String(u.id) : null;
  } catch { return null; }
}

type Mosaique = { image: string; cote: number; tuiles: number[] };

// Fonction SQL réservée au service : l'image et les cases visibles de la partie en cours
async function lireMosaique(uid: string, essai: boolean): Promise<Mosaique | null> {
  const rep = await fetch(URL_SB + '/rest/v1/rpc/' + (essai ? 'quiz_mosaique_essai' : 'quiz_mosaique'), {
    method: 'POST',
    headers: { apikey: SERVICE, Authorization: 'Bearer ' + SERVICE, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_user: uid }),
  });
  if (!rep.ok) throw new Error('Base : ' + rep.status + ' ' + (await rep.text()).slice(0, 200));
  const d = await rep.json();
  if (!d || !d.image || !Array.isArray(d.tuiles)) return null;
  return { image: String(d.image), cote: Number(d.cote) || 4, tuiles: d.tuiles.map(Number) };
}

// Affiches décodées gardées en mémoire (toute la journée, tout le monde joue la même)
const cache = new Map<string, Image>();
async function affiche(chemin: string): Promise<Image> {
  const deja = cache.get(chemin);
  if (deja) return deja;
  if (!/^\/[A-Za-z0-9_\-]+\.(jpg|jpeg|png)$/i.test(chemin)) throw new Error('Chemin d\'image invalide');
  const rep = await fetch('https://image.tmdb.org/t/p/w500' + chemin);
  if (!rep.ok) throw new Error('TMDB image : ' + rep.status);
  const img = await Image.decode(new Uint8Array(await rep.arrayBuffer())) as Image;
  if (cache.size >= 4) cache.delete(cache.keys().next().value as string);
  cache.set(chemin, img);
  return img;
}

function dessiner(img: Image, cote: number, tuiles: number[]): Image {
  const L = img.width, H = img.height;
  const toile = new Image(L, H);
  toile.fill(0x14141cff);
  for (const t of tuiles) {
    if (!(t >= 0 && t < cote * cote)) continue;
    const col = t % cote, lig = Math.floor(t / cote);
    const x0 = Math.floor(col * L / cote), x1 = Math.floor((col + 1) * L / cote);
    const y0 = Math.floor(lig * H / cote), y1 = Math.floor((lig + 1) * H / cote);
    const morceau = img.clone().crop(x0, y0, x1 - x0, y1 - y0);
    toile.composite(morceau, x0, y0);
  }
  return toile;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  const json = (corps: unknown, statut: number) =>
    new Response(JSON.stringify(corps), { status: statut, headers: { ...CORS, 'Content-Type': 'application/json' } });

  const uid = await membreConnecte(req);
  if (!uid) return json({ erreur: 'non_connecte' }, 401);
  if (!SERVICE) return json({ erreur: 'Clé de service absente' }, 500);

  try {
    let essai = false;
    try { essai = !!(await req.json())?.essai; } catch { /* pas de corps */ }
    const m = await lireMosaique(uid, essai);
    if (!m) return json({ erreur: 'pas_de_partie' }, 404);
    const toile = dessiner(await affiche(m.image), m.cote, m.tuiles);
    const jpeg = await toile.encodeJPEG(82);
    return new Response(jpeg, {
      headers: {
        ...CORS,
        'Content-Type': 'image/jpeg',
        'Cache-Control': 'no-store',
        'x-quiz-tuiles': m.tuiles.join(','),
        'x-quiz-cote': String(m.cote),
      },
    });
  } catch (e) {
    return json({ erreur: String((e as Error).message || e) }, 500);
  }
});
