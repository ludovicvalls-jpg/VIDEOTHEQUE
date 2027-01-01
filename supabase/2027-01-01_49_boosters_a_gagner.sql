-- ════════════════════════════════════════════════════════════════════════════
-- 49 · Gagner des boosters : parrainage et série de 7 jours au quiz
-- ════════════════════════════════════════════════════════════════════════════
-- Un booster gagné donne une carte de la saison (carte spéciale rangée « dans les
-- boosters » par un admin) que le membre n'a pas encore.
--
--   · Quiz : 1 booster tous les 7 jours joués d'affilée (trouvé ou non, comme la série).
--   · Parrainage : quand l'ami invité a rangé 10 films différents, 1 booster chacun.
--     10 boosters de parrainage par mois au plus ; les suivants arrivent le mois d'après.
--   · 3 amis parrainés : la ou les cartes « Parrain ».
--   · Saisons : un nom, une date de début et une date de fin. Les cartes d'une saison ne sont
--     dans les boosters qu'entre ces deux jours (compris) ; ceux qui les ont les gardent.
--
-- Tout est compté ici, à partir des vraies parties et des vrais rayons : le site n'a
-- aucun droit d'écriture sur ces tables, il ne peut ni s'offrir un booster ni choisir
-- sa carte. Un booster gagné est gardé tant qu'il n'y a pas de carte à donner.
--
-- Rien n'est effacé. Script rejouable sans risque.
-- À exécuter une fois dans Supabase → SQL Editor → Run.
-- ════════════════════════════════════════════════════════════════════════════

-- 1. Comment se gagne une carte spéciale (vide = seulement offerte par un admin)
--    booster = dans les boosters à gagner ; parrain = offerte au 3e ami parrainé ;
--    archive = retirée des boosters (ceux qui l'ont la gardent)
alter table public.cards add column if not exists gain text;
alter table public.cards drop constraint if exists cards_gain_check;
alter table public.cards add constraint cards_gain_check
  check (gain is null or (kind = 'speciale' and gain in ('booster', 'parrain', 'archive')));

-- Les saisons : créées par un admin, lisibles par les membres, jamais deux le même jour
create table if not exists public.saisons (
  id    uuid primary key default gen_random_uuid(),
  nom   text not null check (char_length(trim(nom)) between 1 and 30),
  debut date not null,
  fin   date not null,
  check (fin >= debut),
  constraint saisons_sans_chevauchement exclude using gist (daterange(debut, fin, '[]') with &&)
);
alter table public.saisons enable row level security;
drop policy if exists saisons_lire on public.saisons;
create policy saisons_lire on public.saisons for select to authenticated using (true);
drop policy if exists saisons_admin on public.saisons;
create policy saisons_admin on public.saisons for all to authenticated
  using (public.is_admin_user()) with check (public.is_admin_user());
revoke all on public.saisons from anon;
grant select, insert, update, delete on public.saisons to authenticated;

-- La saison d'une carte à gagner (une saison qui a des cartes ne peut pas être supprimée)
alter table public.cards add column if not exists saison_id uuid references public.saisons(id);

-- Saison en cours aujourd'hui (heure de Paris), ou rien
create or replace function public.saison_en_cours()
returns uuid language sql stable security definer set search_path = public as $$
  select s.id from public.saisons s where public.quiz_aujourdhui() between s.debut and s.fin limit 1;
$$;
revoke all on function public.saison_en_cours() from public, anon, authenticated;

-- 2. Les boosters gagnés. cle = ce qui l'a fait gagner : jamais deux fois pour la même chose
create table if not exists public.boosters (
  id        uuid primary key default gen_random_uuid(),
  user_id   uuid not null references auth.users(id) on delete cascade,
  motif     text not null check (motif in ('quiz', 'parrain', 'filleul')),
  cle       text not null,
  gagne_le  timestamptz not null default now(),
  ouvert_le timestamptz,
  card_id   uuid references public.cards(id) on delete set null,
  unique (user_id, cle)
);
alter table public.boosters enable row level security;
revoke all on public.boosters from anon, authenticated;

-- 3. Qui a invité qui (un seul parrain par membre)
create table if not exists public.parrainages (
  filleul_id uuid primary key references auth.users(id) on delete cascade,
  parrain_id uuid not null references auth.users(id) on delete cascade,
  cree_le    timestamptz not null default now(),
  valide_le  timestamptz,               -- l'ami a rangé ses 10 films
  check (filleul_id <> parrain_id)
);
create index if not exists parrainages_parrain_idx on public.parrainages (parrain_id);
alter table public.parrainages enable row level security;
revoke all on public.parrainages from anon, authenticated;

-- 4. Date de départ du quiz : 6 jours avant l'installation. Un membre déjà en série
--    gagne donc un premier booster tout de suite, et un seul.
insert into public.reglages (cle, valeur)
values ('boosters_depuis', (public.quiz_aujourdhui() - 6)::text)
on conflict (cle) do nothing;

-- 5. Nouveau type de notification : « ton ami a rangé ses 10 films »
alter table public.notifications drop constraint if exists notifications_type_connu;
alter table public.notifications add constraint notifications_type_connu
  check (type is null or type in ('mention', 'note_comment', 'new_deal', 'wantlist_match', 'reaction', 'commentaire', 'bon_plan_web', 'booster')) not valid;

-- Un membre ne peut pas en fabriquer une fausse (les fonctions ci-dessous, elles, le peuvent)
create or replace function public.notif_booster_reservee()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.type = 'booster' and current_user in ('anon', 'authenticated')
     and (tg_op = 'INSERT' or old.type is distinct from new.type) then
    raise exception 'Notification réservée au site';
  end if;
  return new;
end $$;
drop trigger if exists notif_booster_reservee on public.notifications;
create trigger notif_booster_reservee before insert or update on public.notifications
  for each row execute function public.notif_booster_reservee();

-- 6. Films différents rangés par un membre (reliés à TMDB ; un film en DVD et en Blu-ray = 1)
create or replace function public.boosters_nb_films(p_user uuid)
returns integer language sql stable security definer set search_path = public as $$
  select count(distinct (c.tmdb_id::text || case when coalesce(c.is_series, false) then ':s' else ':f' end))::int
    from public.collection c
   where c.user_id = p_user and c.tmdb_id is not null;
$$;
revoke all on function public.boosters_nb_films(uuid) from public, anon, authenticated;

-- 7. Donne à un membre les boosters qu'il a gagnés et pas encore reçus
create or replace function public.boosters_attribuer(p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_depuis date;
  v_mois   integer;
  r        record;
begin
  select g.valeur::date into v_depuis from reglages g where g.cle = 'boosters_depuis';

  -- Quiz : chaque suite de jours joués, découpée en semaines pleines
  insert into boosters (user_id, motif, cle)
  select p_user, 'quiz', 'quiz:' || (suite.debut + 7 * n - 1)::text
    from (
      select min(j.jour) as debut, count(*)::int as longueur
        from (
          select qp.jour, qp.jour - (row_number() over (order by qp.jour))::int as groupe
            from quiz_parties qp
           where qp.user_id = p_user and qp.repondu_at is not null and qp.jour >= v_depuis
        ) j
       group by j.groupe
    ) suite
    cross join lateral generate_series(1, suite.longueur / 7) as n
  on conflict (user_id, cle) do nothing;

  -- Parrainages qui viennent d'atteindre 10 films (je suis l'ami invité, ou le parrain)
  for r in
    select p.filleul_id from parrainages p
     where p.valide_le is null and (p.filleul_id = p_user or p.parrain_id = p_user)
  loop
    if boosters_nb_films(r.filleul_id) >= 10 then
      update parrainages set valide_le = now() where filleul_id = r.filleul_id and valide_le is null;
      insert into boosters (user_id, motif, cle) values (r.filleul_id, 'filleul', 'bienvenue')
        on conflict (user_id, cle) do nothing;
    end if;
  end loop;

  -- Le booster du parrain (10 par mois au plus : les autres restent à donner le mois suivant)
  for r in
    select p.parrain_id, p.filleul_id from parrainages p
     where p.valide_le is not null and (p.filleul_id = p_user or p.parrain_id = p_user)
       and not exists (select 1 from boosters b where b.user_id = p.parrain_id and b.cle = 'ami:' || p.filleul_id::text)
     order by p.valide_le
  loop
    select count(*) into v_mois from boosters b
     where b.user_id = r.parrain_id and b.motif = 'parrain'
       and b.gagne_le >= date_trunc('month', now() at time zone 'Europe/Paris') at time zone 'Europe/Paris';
    if v_mois < 10 then
      insert into boosters (user_id, motif, cle) values (r.parrain_id, 'parrain', 'ami:' || r.filleul_id::text)
        on conflict (user_id, cle) do nothing;
      if found then
        insert into notifications (user_id, from_user_id, type, seen, meta)
        values (r.parrain_id, r.filleul_id, 'booster', false, '{"motif": "parrain"}'::jsonb);
      end if;
    end if;
  end loop;

  -- 3 amis parrainés : les cartes « Parrain »
  if (select count(*) from boosters b where b.user_id = p_user and b.motif = 'parrain') >= 3 then
    insert into user_cards (user_id, card_id, seen)
    select p_user, c.id, false from cards c where c.kind = 'speciale' and c.gain = 'parrain'
    on conflict (user_id, card_id) do nothing;
  end if;
end $$;
revoke all on function public.boosters_attribuer(uuid) from public, anon, authenticated;

-- 8. Ce qu'affiche la page « Gagner des boosters » (et donne au passage ce qui est gagné)
create or replace function public.boosters_etat()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_moi    uuid := auth.uid();
  v_auj    date := quiz_aujourdhui();
  v_depuis date;
  v_fin    date;
  v_serie  integer := 0;
  v_faits  integer := 0;
  v_saison uuid := saison_en_cours();
begin
  if v_moi is null then raise exception 'Connexion requise'; end if;
  perform quiz_cloturer();
  perform boosters_attribuer(v_moi);

  -- Jours faits vers le prochain booster du quiz (7 sur 7 reste affiché jusqu'au lendemain)
  select g.valeur::date into v_depuis from reglages g where g.cle = 'boosters_depuis';
  select max(qp.jour) into v_fin from quiz_parties qp where qp.user_id = v_moi and qp.repondu_at is not null;
  if v_fin >= v_auj - 1 and v_fin >= v_depuis then
    v_serie := least(quiz_serie_jusqu_a(v_moi, v_fin), v_fin - v_depuis + 1);
    v_faits := v_serie % 7;
    if v_faits = 0 and v_serie > 0 and v_fin = v_auj then v_faits := 7; end if;
  end if;

  return jsonb_build_object(
    'a_ouvrir', (select count(*) from boosters b where b.user_id = v_moi and b.ouvert_le is null),
    'ouverts',  (select count(*) from boosters b where b.user_id = v_moi and b.ouvert_le is not null),
    'quiz', jsonb_build_object('faits', v_faits, 'joue', coalesce(v_fin = v_auj, false)),
    'saison', (
      select jsonb_build_object('total', count(*), 'miennes', count(u.card_id),
               'nom', (select s.nom from saisons s where s.id = v_saison),
               'jours', (select s.fin - v_auj + 1 from saisons s where s.id = v_saison),
               'suivante', (select jsonb_build_object('nom', s.nom, 'debut', s.debut) from saisons s
                             where s.debut > v_auj order by s.debut limit 1))
        from cards c left join user_cards u on u.card_id = c.id and u.user_id = v_moi
       where c.kind = 'speciale' and c.gain = 'booster' and c.saison_id = v_saison),
    'carte_parrain', exists (select 1 from cards c where c.kind = 'speciale' and c.gain = 'parrain'),
    'amis_valides', (select count(*) from boosters b where b.user_id = v_moi and b.motif = 'parrain'),
    'amis', coalesce((
      select jsonb_agg(jsonb_build_object('id', a.filleul_id, 'pseudo', a.username, 'valide', a.valide_le is not null,
                                          'films', case when a.valide_le is not null then 10 else least(10, boosters_nb_films(a.filleul_id)) end)
                       order by a.cree_le desc)
        from (select p.filleul_id, p.valide_le, p.cree_le, pr.username
                from parrainages p join profiles pr on pr.id = p.filleul_id
               where p.parrain_id = v_moi order by p.cree_le desc limit 50) a
    ), '[]'::jsonb),
    'parrain', (
      select jsonb_build_object('id', p.parrain_id, 'pseudo', pr.username, 'valide', p.valide_le is not null,
                                'films', least(10, boosters_nb_films(v_moi)))
        from parrainages p join profiles pr on pr.id = p.parrain_id
       where p.filleul_id = v_moi)
  );
end $$;
revoke all on function public.boosters_etat() from public, anon;
grant execute on function public.boosters_etat() to authenticated;

-- 9. Ouvrir un booster : une carte de la saison que je n'ai pas, tirée par la base
--    (une commune sort 6 fois plus souvent qu'une légendaire, une rare 3 fois).
--    Renvoie {carte} ; {vide} : pas de carte à donner, le booster est gardé ; {aucun} : rien à ouvrir
create or replace function public.booster_ouvrir()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_moi     uuid := auth.uid();
  v_booster uuid;
  v_carte   uuid;
begin
  if v_moi is null then raise exception 'Connexion requise'; end if;
  select b.id into v_booster from boosters b
   where b.user_id = v_moi and b.ouvert_le is null
   order by b.gagne_le, b.id limit 1 for update;
  if v_booster is null then return '{"aucun": true}'::jsonb; end if;

  select c.id into v_carte from cards c
   where c.kind = 'speciale' and c.gain = 'booster' and c.saison_id = saison_en_cours()
     and not exists (select 1 from user_cards u where u.user_id = v_moi and u.card_id = c.id)
   order by -ln(1 - random()) / case c.rarity when 'legendaire' then 1 when 'rare' then 3 else 6 end
   limit 1;
  if v_carte is null then return '{"vide": true}'::jsonb; end if;

  insert into user_cards (user_id, card_id, seen) values (v_moi, v_carte, false)
    on conflict (user_id, card_id) do nothing;
  update boosters set ouvert_le = now(), card_id = v_carte where id = v_booster;
  return jsonb_build_object('carte', v_carte);
end $$;
revoke all on function public.booster_ouvrir() from public, anon;
grant execute on function public.booster_ouvrir() to authenticated;

-- 10. Le nouveau membre dit qui l'a invité (pseudo du lien). Accepté une seule fois, dans
--     les 7 jours qui suivent l'inscription, et seulement si le parrain était là avant lui.
create or replace function public.parrain_declarer(p_pseudo text)
returns boolean language plpgsql security definer set search_path = public as $$
declare
  v_moi     uuid := auth.uid();
  v_inscrit timestamptz;
  v_parrain uuid;
begin
  if v_moi is null then raise exception 'Connexion requise'; end if;
  select u.created_at into v_inscrit from auth.users u where u.id = v_moi;
  if v_inscrit is null or v_inscrit < now() - interval '7 days' then return false; end if;
  select p.id into v_parrain from profiles p join auth.users u on u.id = p.id
   where lower(p.username) = lower(trim(p_pseudo)) and u.created_at < v_inscrit
   limit 1;
  if v_parrain is null or v_parrain = v_moi then return false; end if;
  insert into parrainages (filleul_id, parrain_id) values (v_moi, v_parrain)
    on conflict (filleul_id) do nothing;
  return found;
end $$;
revoke all on function public.parrain_declarer(text) from public, anon;
grant execute on function public.parrain_declarer(text) to authenticated;

notify pgrst, 'reload schema';

-- Vérification : doit afficher tables = 3, fonctions = 3 et la date de départ du quiz
select
  (select count(*) from information_schema.tables where table_schema = 'public' and table_name in ('boosters', 'parrainages', 'saisons')) as tables,
  (select count(*) from pg_proc where pronamespace = 'public'::regnamespace and proname in ('boosters_etat', 'booster_ouvrir', 'parrain_declarer')) as fonctions,
  (select valeur from public.reglages where cle = 'boosters_depuis') as quiz_compte_depuis;
