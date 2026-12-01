-- Ciné-Club : séances entre membres (30 novembre 2026)
-- Remplace les sondages ciné (movie_polls), qui restent lisibles en archive.
-- Une séance : un organisateur, une date, un mode (visio, lieu, chacun chez soi),
-- des films proposés (par l'organisateur et, s'il le permet, par les membres) et un vote
-- jusqu'à fin_vote. Le film gagnant (le plus de votes, à égalité le premier proposé) est
-- calculé par le site. Ensuite les membres disent s'ils viennent, et après la séance ils notent le film.
-- La discussion réutilise la table commentaires (cible_type 'seance') ; les réactions du fil aussi.
-- Tant que ce script n'est pas exécuté, le Ciné-Club affiche un message d'attente.
-- À exécuter en une fois dans Supabase > SQL Editor.

begin;

-- ── SÉANCES ──
create table if not exists public.seances (
  id uuid primary key default gen_random_uuid(),
  created_by uuid not null default auth.uid() references auth.users(id) on delete cascade,
  titre text not null check (char_length(titre) between 1 and 80),
  description text check (char_length(description) <= 1000),
  date_seance timestamptz not null,
  fin_vote timestamptz not null,
  mode text not null default 'visio' check (mode in ('visio','lieu','libre')),
  lien text check (char_length(lien) <= 300),
  lieu text check (char_length(lieu) <= 150),
  propositions_ouvertes boolean not null default true,
  created_at timestamptz not null default now(),
  check (fin_vote <= date_seance)
);
create index if not exists seances_date_idx on public.seances (date_seance desc);

-- ── FILMS PROPOSÉS ──
create table if not exists public.seance_films (
  id uuid primary key default gen_random_uuid(),
  seance_id uuid not null references public.seances(id) on delete cascade,
  tmdb_id text not null,
  titre text not null check (char_length(titre) <= 200),
  annee text check (char_length(annee) <= 4),
  poster_url text check (char_length(poster_url) <= 300),
  backdrop_url text check (char_length(backdrop_url) <= 300),
  propose_par uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  unique (seance_id, tmdb_id)
);
create index if not exists seance_films_seance_idx on public.seance_films (seance_id);

-- ── VOTES (un par membre et par séance, modifiable jusqu'à la fin du vote) ──
create table if not exists public.seance_votes (
  seance_id uuid not null references public.seances(id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  film_id uuid not null references public.seance_films(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (seance_id, user_id)
);

-- ── PARTICIPANTS ──
create table if not exists public.seance_participants (
  seance_id uuid not null references public.seances(id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  reponse text not null check (reponse in ('oui','peut-etre')),
  created_at timestamptz not null default now(),
  primary key (seance_id, user_id)
);

-- ── NOTES APRÈS LA SÉANCE ──
create table if not exists public.seance_avis (
  seance_id uuid not null references public.seances(id) on delete cascade,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  note smallint not null check (note between 1 and 5),
  texte text check (char_length(texte) <= 500),
  created_at timestamptz not null default now(),
  primary key (seance_id, user_id)
);

-- Le vote d'une séance est-il encore ouvert ? (lit la séance malgré les règles d'accès)
create or replace function public.seance_vote_ouvert(s uuid)
returns boolean language sql stable security definer set search_path = public
as $$ select exists (select 1 from public.seances where id = s and now() < fin_vote); $$;

-- Peut-on proposer un film ? (l'organisateur toujours ; un membre si les propositions sont ouvertes,
-- avant la fin du vote)
create or replace function public.seance_peut_proposer(s uuid)
returns boolean language sql stable security definer set search_path = public
as $$
  select exists (select 1 from public.seances
    where id = s and (created_by = auth.uid() or (propositions_ouvertes and now() < fin_vote)));
$$;

create or replace function public.seance_organisateur(s uuid)
returns boolean language sql stable security definer set search_path = public
as $$ select exists (select 1 from public.seances where id = s and created_by = auth.uid()); $$;

revoke all on function public.seance_vote_ouvert(uuid) from public, anon;
revoke all on function public.seance_peut_proposer(uuid) from public, anon;
revoke all on function public.seance_organisateur(uuid) from public, anon;
grant execute on function public.seance_vote_ouvert(uuid) to authenticated;
grant execute on function public.seance_peut_proposer(uuid) to authenticated;
grant execute on function public.seance_organisateur(uuid) to authenticated;

-- ── RÈGLES D'ACCÈS ──
alter table public.seances enable row level security;
alter table public.seance_films enable row level security;
alter table public.seance_votes enable row level security;
alter table public.seance_participants enable row level security;
alter table public.seance_avis enable row level security;

drop policy if exists "Séances visibles par les membres" on public.seances;
create policy "Séances visibles par les membres" on public.seances for select to authenticated using (true);
drop policy if exists "Organiser une séance" on public.seances;
create policy "Organiser une séance" on public.seances for insert to authenticated with check (auth.uid() = created_by);
drop policy if exists "Modifier sa séance" on public.seances;
create policy "Modifier sa séance" on public.seances for update to authenticated
  using (auth.uid() = created_by or public.is_admin_user()) with check (auth.uid() = created_by or public.is_admin_user());
drop policy if exists "Supprimer sa séance" on public.seances;
create policy "Supprimer sa séance" on public.seances for delete to authenticated
  using (auth.uid() = created_by or public.is_admin_user());

drop policy if exists "Films de séance visibles" on public.seance_films;
create policy "Films de séance visibles" on public.seance_films for select to authenticated using (true);
drop policy if exists "Proposer un film" on public.seance_films;
create policy "Proposer un film" on public.seance_films for insert to authenticated
  with check (auth.uid() = propose_par and public.seance_peut_proposer(seance_id));
drop policy if exists "Retirer un film proposé" on public.seance_films;
create policy "Retirer un film proposé" on public.seance_films for delete to authenticated
  using (auth.uid() = propose_par or public.seance_organisateur(seance_id) or public.is_admin_user());

drop policy if exists "Votes visibles" on public.seance_votes;
create policy "Votes visibles" on public.seance_votes for select to authenticated using (true);
drop policy if exists "Voter" on public.seance_votes;
create policy "Voter" on public.seance_votes for insert to authenticated
  with check (auth.uid() = user_id and public.seance_vote_ouvert(seance_id));
drop policy if exists "Changer son vote" on public.seance_votes;
create policy "Changer son vote" on public.seance_votes for update to authenticated
  using (auth.uid() = user_id and public.seance_vote_ouvert(seance_id))
  with check (auth.uid() = user_id and public.seance_vote_ouvert(seance_id));
drop policy if exists "Retirer son vote" on public.seance_votes;
create policy "Retirer son vote" on public.seance_votes for delete to authenticated
  using (auth.uid() = user_id and public.seance_vote_ouvert(seance_id));

drop policy if exists "Participants visibles" on public.seance_participants;
create policy "Participants visibles" on public.seance_participants for select to authenticated using (true);
drop policy if exists "Répondre présent" on public.seance_participants;
create policy "Répondre présent" on public.seance_participants for insert to authenticated with check (auth.uid() = user_id);
drop policy if exists "Changer sa réponse" on public.seance_participants;
create policy "Changer sa réponse" on public.seance_participants for update to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists "Ne plus venir" on public.seance_participants;
create policy "Ne plus venir" on public.seance_participants for delete to authenticated using (auth.uid() = user_id);

drop policy if exists "Notes visibles" on public.seance_avis;
create policy "Notes visibles" on public.seance_avis for select to authenticated using (true);
drop policy if exists "Noter la séance" on public.seance_avis;
create policy "Noter la séance" on public.seance_avis for insert to authenticated with check (auth.uid() = user_id);
drop policy if exists "Modifier sa note" on public.seance_avis;
create policy "Modifier sa note" on public.seance_avis for update to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists "Retirer sa note" on public.seance_avis;
create policy "Retirer sa note" on public.seance_avis for delete to authenticated
  using (auth.uid() = user_id or public.is_admin_user());

revoke all on public.seances, public.seance_films, public.seance_votes, public.seance_participants, public.seance_avis from anon;
revoke truncate, trigger, references on public.seances, public.seance_films, public.seance_votes, public.seance_participants, public.seance_avis from authenticated;

-- ── Réactions et commentaires du fil : accepter les séances ──
alter table public.reactions drop constraint if exists reactions_cible_type_check;
alter table public.reactions add constraint reactions_cible_type_check
  check (cible_type in ('ajouts','note','deal','sondage','flashback','seance'));
alter table public.commentaires drop constraint if exists commentaires_cible_type_check;
alter table public.commentaires add constraint commentaires_cible_type_check
  check (cible_type in ('ajouts','post','deal','sondage','flashback','seance'));

-- Signaler aussi un commentaire de séance : la table signalements accepte déjà 'commentaire'.

commit;
