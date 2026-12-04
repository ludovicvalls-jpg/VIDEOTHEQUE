-- Bibliothèque ciné : les livres sur le cinéma (Extras) et ceux que chaque membre possède
-- À exécuter une fois dans Supabase → SQL Editor.
--
-- livres         : le catalogue commun (un livre = une ligne, ISBN unique quand il existe ;
--                  les fanzines et vieilles revues n'en ont souvent pas). Ajouté par n'importe quel membre,
--                  modifié ou supprimé par celui qui l'a ajouté ou par un admin.
-- livres_membres : « Je l'ai » (un membre, un livre). Lisible par tous les membres connectés
--                  (« ils l'ont » sur la fiche, livres affichés dans le rayon), chacun n'écrit que les siennes.

create table if not exists public.livres (
  id uuid primary key default gen_random_uuid(),
  isbn text unique check (isbn is null or isbn ~ '^[0-9]{9}[0-9X]$|^[0-9]{13}$'),
  titre text not null check (char_length(titre) between 1 and 300),
  auteurs text check (char_length(auteurs) <= 300),
  editeur text check (char_length(editeur) <= 150),
  annee text check (annee is null or annee ~ '^[0-9]{4}$'),
  couverture text check (char_length(couverture) <= 600),
  resume text check (char_length(resume) <= 4000),
  theme text not null check (theme in ('bd', 'fanzine', 'beau-livre', 'roman', 'biographie', 'essai', 'making-of', 'guide', 'scenario')),
  -- Film / série ou personne dont parle le livre (facultatif) : relie la fiche du livre à TMDB
  tmdb_id text check (char_length(tmdb_id) <= 20),
  tmdb_serie boolean not null default false,
  sujet text check (char_length(sujet) <= 200),   -- « Alien (1979) », « Stanley Kubrick »…
  ajoute_par uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz
);
create index if not exists livres_theme_idx on public.livres (theme);
create index if not exists livres_tmdb_idx on public.livres (tmdb_id) where tmdb_id is not null;

alter table public.livres enable row level security;
drop policy if exists livres_lecture on public.livres;
create policy livres_lecture on public.livres for select to authenticated using (true);
drop policy if exists livres_ajout on public.livres;
create policy livres_ajout on public.livres for insert to authenticated with check (ajoute_par = auth.uid());
drop policy if exists livres_modif on public.livres;
create policy livres_modif on public.livres for update to authenticated
  using (ajoute_par = auth.uid() or public.is_admin_user())
  with check (ajoute_par = auth.uid() or public.is_admin_user());
drop policy if exists livres_suppr on public.livres;
create policy livres_suppr on public.livres for delete to authenticated
  using (ajoute_par = auth.uid() or public.is_admin_user());

create table if not exists public.livres_membres (
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  livre_id uuid not null references public.livres(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, livre_id)
);
create index if not exists livres_membres_livre_idx on public.livres_membres (livre_id);

alter table public.livres_membres enable row level security;
drop policy if exists livres_membres_lecture on public.livres_membres;
create policy livres_membres_lecture on public.livres_membres for select to authenticated using (true);
drop policy if exists livres_membres_ajout on public.livres_membres;
create policy livres_membres_ajout on public.livres_membres for insert to authenticated with check (user_id = auth.uid());
drop policy if exists livres_membres_suppr on public.livres_membres;
create policy livres_membres_suppr on public.livres_membres for delete to authenticated using (user_id = auth.uid());

-- « Supprimer mon compte » (supprimer_mon_compte) efface les lignes liées par clé étrangère :
-- livres_membres part avec le compte ; les livres ajoutés restent au catalogue (ajoute_par devient vide).
