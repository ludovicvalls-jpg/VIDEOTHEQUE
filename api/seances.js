// Horaires de cinéma pour « Mon cinéma » : relais vers l'API publique de MesSeances.fr, selon ses conditions
// d'utilisation (https://messeances.fr/api/v1/openapi.json) : appels depuis un serveur, requêtes identifiées
// (User-Agent), réponses gardées en mémoire. Adresses vues par le site (réécrites dans vercel.json) :
//   /seances-api/cities                         → tous les cinémas, gardés 24 h
//   /seances-api/cinema/SLUG?date=AAAA-MM-JJ    → séances d'un cinéma, gardées 30 min
// La mémoire est celle du réseau de Vercel (Vercel-CDN-Cache-Control), partagée entre les membres.
const SOURCE = 'https://messeances.fr/api/v1/';
const IDENTITE = 'MaVideotheque/1.0 (+https://www.mavideotheque.fr)';

module.exports = async (req, res) => {
  const repondre = (statut, corps, garde) => {
    res.statusCode = statut;
    res.setHeader('Content-Type', 'application/json; charset=utf-8');
    res.setHeader('Cache-Control', 'no-store'); // le navigateur a sa propre copie (localStorage)
    if(garde) res.setHeader('Vercel-CDN-Cache-Control', 'max-age=' + garde + ', stale-while-revalidate=600');
    res.end(corps);
  };
  const erreur = (statut, code, garde) => repondre(statut, JSON.stringify({error: {code}}), garde);
  if(req.method !== 'GET') return erreur(405, 'method');

  // Rien d'autre que ces deux lectures ne passe : ce n'est pas un relais ouvert
  const q = new URL(req.url, 'http://local').searchParams, cinema = q.get('cinema'), date = q.get('date');
  let chemin, garde;
  if(q.get('liste') === '1' && !cinema){ chemin = 'cities'; garde = 86400; }
  else if(/^[\w.-]{1,80}$/.test(cinema || '') && !/^\.+$/.test(cinema) && /^20\d\d-[01]\d-[0-3]\d$/.test(date || '')){
    chemin = 'theaters/' + cinema + '/showtimes?date=' + date; garde = 1800;
  }
  else return erreur(400, 'invalid_query');

  try{
    const r = await fetch(SOURCE + chemin, {headers: {'User-Agent': IDENTITE, Accept: 'application/json'}, signal: AbortSignal.timeout(8000)});
    if(r.status === 404) return erreur(404, 'not_found', 600);
    if(!r.ok){
      if(r.headers.get('retry-after')) res.setHeader('Retry-After', r.headers.get('retry-after'));
      return erreur(r.status === 429 ? 429 : 502, 'source');
    }
    return repondre(200, await r.text(), garde);
  }catch(e){
    console.error('MesSeances :', e);
    return erreur(502, 'source');
  }
};
