// Fonction relais « codes-barres » (Supabase Edge Function)
// ---------------------------------------------------------
// Reçoit un code-barres (EAN-13, UPC-A…) et cherche le produit dans la base
// gratuite UPCitemdb (formule d'essai : 100 recherches par jour, sans clé).
// UPCitemdb refuse les appels directs depuis un navigateur (CORS), d'où ce relais.
// Les réponses sont gardées en mémoire pour ne pas user le quota.
//
// Seuls les membres connectés peuvent l'appeler (option « Verify JWT » activée).
// Installation : voir supabase/2026-12-01_16_codes_barres_installation.md

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

type Resultat = {
  code: string;
  trouve: boolean;
  titre: string | null;
  marque: string | null;
  description: string | null;
  image: string | null;
  source: string;
  restant?: number | null;   // recherches restantes aujourd'hui (UPCitemdb)
  erreur?: string;
};

const cache = new Map<string, Resultat>();

function reponse(corps: unknown, status = 200) {
  return new Response(JSON.stringify(corps), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });
}

async function chercherUpcitemdb(code: string): Promise<Resultat> {
  const rep = await fetch('https://api.upcitemdb.com/prod/trial/lookup?upc=' + encodeURIComponent(code), {
    headers: { 'Accept': 'application/json', 'User-Agent': 'MaVideotheque/1.0 (scan de codes-barres)' },
  });
  const restant = Number(rep.headers.get('X-RateLimit-Remaining'));
  const base = { code, source: 'UPCitemdb', restant: isFinite(restant) ? restant : null };
  if (rep.status === 429) return { ...base, trouve: false, titre: null, marque: null, description: null, image: null, erreur: 'limite' };
  const data = await rep.json().catch(() => ({}));
  if (data.code === 'INVALID_UPC') return { ...base, trouve: false, titre: null, marque: null, description: null, image: null, erreur: 'code_invalide' };
  const item = Array.isArray(data.items) && data.items[0];
  if (!rep.ok && !item) return { ...base, trouve: false, titre: null, marque: null, description: null, image: null, erreur: 'service_' + rep.status };
  if (!item) return { ...base, trouve: false, titre: null, marque: null, description: null, image: null };
  return {
    ...base,
    trouve: true,
    titre: item.title || null,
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
    const res = await chercherUpcitemdb(propre);
    // On ne garde en mémoire que les vraies réponses (pas les erreurs de quota ou de service)
    if (!res.erreur || res.erreur === 'code_invalide') cache.set(propre, res);
    return reponse(res);
  } catch (e) {
    return reponse({ erreur: String((e as Error).message || e) }, 500);
  }
});
