-- Album : cartes spéciales offertes selon le jour de connexion, et nom personnalisé
-- À exécuter une fois dans Supabase → SQL Editor, APRÈS 2026-12-06_26_cartes_cadeau_message.sql.
--
-- 1) etiquette : le nom affiché en haut de la carte à la place de « SPÉCIALE »
--    (ex. « Cadeau de bienvenue », « Journée des ninjas »), et en grand sur l'écran du cadeau.
-- 2) offerte_du / offerte_au : la carte est donnée aux membres qui se connectent entre ces deux
--    jours (heure de Paris, bornes comprises ; offerte_au vide = un seul jour). Elle n'est PAS
--    donnée aux membres qui ne se connectent pas ces jours-là, ni aux futurs inscrits après la date.
--    Le site l'ajoute lui-même à la connexion (règle user_cards_insert_speciales) ; la fonction
--    offrir_carte_jours la donne aussi tout de suite à ceux qui sont déjà passés ce jour-là
--    (d'après profiles.last_seen_at).

alter table public.cards add column if not exists etiquette text;
alter table public.cards add column if not exists offerte_du date;
alter table public.cards add column if not exists offerte_au date;

alter table public.cards drop constraint if exists cards_etiquette_longueur;
alter table public.cards add constraint cards_etiquette_longueur
  check (etiquette is null or char_length(etiquette) <= 30);
alter table public.cards drop constraint if exists cards_offerte_periode;
alter table public.cards add constraint cards_offerte_periode
  check (offerte_au is null or offerte_du is null or offerte_au >= offerte_du);

-- Un membre peut s'ajouter lui-même une carte spéciale offerte à tous,
-- ou offerte aux membres qui se connectent aujourd'hui (heure de Paris)
drop policy if exists user_cards_insert_speciales on public.user_cards;
create policy user_cards_insert_speciales on public.user_cards
  for insert to authenticated
  with check (
    user_cards.user_id = auth.uid()
    and exists (
      select 1 from public.cards c
       where c.id = user_cards.card_id and c.kind = 'speciale'
         and (c.offerte_tous
              or ((now() at time zone 'Europe/Paris')::date
                  between c.offerte_du and coalesce(c.offerte_au, c.offerte_du)))
    )
  );

-- Offrir une carte spéciale aux membres qui se connectent du p_du au p_au (p_au vide = p_du seul).
-- Réservé aux admins. La carte n'est plus « offerte à tous » (les futurs inscrits ne l'auront plus).
-- Renvoie le nombre de membres qui la reçoivent tout de suite (déjà connectés pendant la période).
create or replace function public.offrir_carte_jours(p_card uuid, p_du date, p_au date default null, p_message text default null)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_au date := coalesce(p_au, p_du);
  v_mot text := nullif(left(trim(coalesce(p_message, '')), 200), '');
  v_nb integer;
begin
  if not exists (select 1 from profiles where id = auth.uid() and is_admin) then
    raise exception 'Réservé aux admins';
  end if;
  if not exists (select 1 from cards where id = p_card and kind = 'speciale') then
    raise exception 'Ce n''est pas une carte spéciale';
  end if;
  if p_du is null then
    raise exception 'Choisis le jour';
  end if;
  if v_au < p_du then
    raise exception 'La date de fin est avant la date de début';
  end if;

  update cards set offerte_tous = false, offerte_du = p_du, offerte_au = v_au,
                   message = coalesce(v_mot, message)
   where id = p_card;

  -- Ceux qui sont déjà passés pendant la période (dernière connexion connue)
  insert into user_cards (user_id, card_id, seen, message)
    select p.id, p_card, false, coalesce(v_mot, (select message from cards where id = p_card)) from profiles p
     where p.last_seen_at is not null
       and (p.last_seen_at at time zone 'Europe/Paris')::date between p_du and v_au
    on conflict (user_id, card_id) do nothing;
  get diagnostics v_nb = row_count;
  return v_nb;
end;
$$;

revoke all on function public.offrir_carte_jours(uuid, date, date, text) from public, anon;
grant execute on function public.offrir_carte_jours(uuid, date, date, text) to authenticated;

-- « Offrir à tous » efface la période (sinon la carte resterait limitée à ces jours)
create or replace function public.cards_offerte_tous_sans_periode()
returns trigger language plpgsql as $$
begin
  if new.offerte_tous then new.offerte_du := null; new.offerte_au := null; end if;
  return new;
end;
$$;
drop trigger if exists cards_offerte_tous_sans_periode on public.cards;
create trigger cards_offerte_tous_sans_periode before update of offerte_tous on public.cards
  for each row execute function public.cards_offerte_tous_sans_periode();

-- Vérification
select column_name from information_schema.columns
 where table_name = 'cards' and column_name in ('etiquette', 'offerte_du', 'offerte_au');
