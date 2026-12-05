-- Album : cartes spéciales (cadeaux de l'admin)
-- À exécuter une fois dans Supabase → SQL Editor.
--
-- Une carte spéciale ne se gagne pas avec le rayon : un admin l'offre
--   - à tous les membres (offerte_tous = true : ceux qui s'inscriront plus tard la reçoivent aussi) ;
--   - ou à un membre précis, par son pseudo (on peut l'offrir ensuite à d'autres).
-- kind = 'speciale', tmdb_id et person_id vides (aucune règle « film » ou « personne » ne peut
-- l'attribuer) ; le film ou la personne qui a servi au dessin est gardé dans sujet (jsonb),
-- pour pouvoir la modifier. message = petit mot affiché à l'ouverture du booster.

alter table public.cards add column if not exists sujet jsonb;
alter table public.cards add column if not exists message text;
alter table public.cards add column if not exists offerte_tous boolean not null default false;

alter table public.cards drop constraint if exists cards_kind_check;
alter table public.cards add constraint cards_kind_check
  check (kind in ('film', 'acteur', 'realisateur', 'speciale'));

alter table public.cards drop constraint if exists cards_personne_check;
alter table public.cards add constraint cards_personne_check
  check (kind in ('film', 'speciale') or person_id is not null);

alter table public.cards drop constraint if exists cards_message_longueur;
alter table public.cards add constraint cards_message_longueur
  check (message is null or char_length(message) <= 200);

-- Un membre peut s'ajouter lui-même une carte spéciale offerte à tous (nouveaux inscrits)
drop policy if exists user_cards_insert_speciales on public.user_cards;
create policy user_cards_insert_speciales on public.user_cards
  for insert to authenticated
  with check (
    user_cards.user_id = auth.uid()
    and exists (select 1 from public.cards c
                where c.id = user_cards.card_id and c.kind = 'speciale' and c.offerte_tous)
  );

-- Offrir une carte spéciale : p_pseudo vide = à tous les membres. Réservé aux admins.
-- Renvoie le nombre de membres qui la reçoivent (ceux qui l'avaient déjà ne comptent pas).
create or replace function public.offrir_carte(p_card uuid, p_pseudo text default null)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_membre uuid;
  v_nb integer;
begin
  if not exists (select 1 from profiles where id = auth.uid() and is_admin) then
    raise exception 'Réservé aux admins';
  end if;
  if not exists (select 1 from cards where id = p_card and kind = 'speciale') then
    raise exception 'Ce n''est pas une carte spéciale';
  end if;

  if coalesce(trim(p_pseudo), '') = '' then
    update cards set offerte_tous = true where id = p_card;
    insert into user_cards (user_id, card_id, seen)
      select p.id, p_card, false from profiles p
      on conflict (user_id, card_id) do nothing;
    get diagnostics v_nb = row_count;
    return v_nb;
  end if;

  select id into v_membre from profiles
   where lower(username) = lower(trim(p_pseudo)) limit 1;
  if v_membre is null then
    raise exception 'Aucun membre avec le pseudo « % »', trim(p_pseudo);
  end if;
  insert into user_cards (user_id, card_id, seen) values (v_membre, p_card, false)
    on conflict (user_id, card_id) do nothing;
  get diagnostics v_nb = row_count;
  return v_nb;
end;
$$;

revoke all on function public.offrir_carte(uuid, text) from public, anon;
grant execute on function public.offrir_carte(uuid, text) to authenticated;

-- Vérification
select column_name from information_schema.columns
 where table_name = 'cards' and column_name in ('sujet', 'message', 'offerte_tous');
