-- Corrections des règles d'accès (7 décembre 2026), après lecture du résultat du script 28.
-- À exécuter une fois dans Supabase → SQL Editor. Ne supprime ni ne modifie aucune donnée.
-- Chaque bloc est indépendant : s'il échoue, il l'écrit dans l'onglet Messages et le reste continue.
--
-- 1. Messages : le destinataire pouvait modifier TOUT le message reçu (règle « Marquer comme lu »
--    sans limite de colonnes) : changer le texte, ou l'expéditeur pour fabriquer un faux message
--    « de » n'importe qui (et ainsi pouvoir laisser un faux avis, ou truquer une preuve en cas de litige).
--    → seul « seen » (lu) peut changer.
-- 2. Album : un membre pouvait changer la carte d'une de ses lignes user_cards (card_id) et s'offrir
--    n'importe quelle carte, même légendaire ou spéciale. → seul « seen » (booster ouvert) peut changer.
-- 3. Bons plans : n'importe quel membre pouvait écrire n'importe quel nombre de 🔥 / 💀 sur
--    n'importe quel bon plan (le site calculait les compteurs lui-même). → la base recalcule toujours
--    les compteurs à partir des vrais votes (deal_votes), quoi que le site envoie.
-- 4. Notifications : un membre bloqué pouvait encore envoyer des notifications (mentions…) à qui
--    l'a bloqué. → même règle que pour les messages.
-- 5. Modération : un admin ne pouvait pas supprimer le post du Mur ou la note de film d'un autre
--    membre (la suppression était ignorée sans erreur). → règles de suppression pour les admins.
-- 6. Fonctions sans search_path fixé (dont is_admin_user, utilisée par toutes les règles) : fixé.

-- 1 et 2. Seul le statut « lu » / « vu » peut changer
create or replace function public.seul_seen_modifiable()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null or public.is_admin_user() then return new; end if;  -- SQL Editor, fonctions internes, admins
  if (to_jsonb(new) - 'seen') is distinct from (to_jsonb(old) - 'seen') then
    raise exception 'Seul le statut « vu » peut être modifié';
  end if;
  return new;
end $$;
revoke all on function public.seul_seen_modifiable() from public, anon, authenticated;

drop trigger if exists messages_seul_seen on public.messages;
create trigger messages_seul_seen before update on public.messages
  for each row execute function public.seul_seen_modifiable();

drop trigger if exists user_cards_seul_seen on public.user_cards;
create trigger user_cards_seul_seen before update on public.user_cards
  for each row execute function public.seul_seen_modifiable();

-- 3. Compteurs des bons plans recalculés par la base
create or replace function public.proteger_deals()
returns trigger
language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is not null and auth.uid() is distinct from old.user_id and not public.is_admin_user()
     and (to_jsonb(new) - 'votes_hot' - 'votes_dead') is distinct from (to_jsonb(old) - 'votes_hot' - 'votes_dead') then
    raise exception 'Seul l''auteur du bon plan peut le modifier';
  end if;
  -- Les compteurs viennent toujours des vrais votes (un vote par membre), jamais du site
  new.votes_hot  := (select count(distinct v.user_id) from public.deal_votes v where v.deal_id = new.id and v.vote = 'hot');
  new.votes_dead := (select count(distinct v.user_id) from public.deal_votes v where v.deal_id = new.id and v.vote = 'dead');
  return new;
end $$;
drop trigger if exists proteger_deals on public.deals;
create trigger proteger_deals before update on public.deals
  for each row execute function public.proteger_deals();

-- Un seul vote par membre et par bon plan (ignoré s'il existe déjà des doublons)
do $$ begin
  create unique index if not exists deal_votes_un_par_membre on public.deal_votes (deal_id, user_id);
exception when others then raise notice 'deal_votes : index unique ignoré (doublons ?) : %', sqlerrm;
end $$;

-- 4. Pas de notification à qui m'a bloqué
drop policy if exists "Pas de notification à qui m'a bloqué" on public.notifications;
create policy "Pas de notification à qui m'a bloqué" on public.notifications
  as restrictive for insert to authenticated with check (not public.m_a_bloque(user_id));

-- 5. Les admins peuvent supprimer posts et notes de film (modération)
drop policy if exists "Admins suppriment les posts" on public.posts;
create policy "Admins suppriment les posts" on public.posts
  for delete to authenticated using (public.is_admin_user());

drop policy if exists "Admins suppriment les notes de film" on public.film_note_comments;
create policy "Admins suppriment les notes de film" on public.film_note_comments
  for delete to authenticated using (public.is_admin_user());

-- 6. search_path fixé sur les fonctions qui n'en avaient pas
do $$
declare f text;
begin
  foreach f in array array['is_admin_user()', 'protect_deal_fields()', 'protect_is_admin()', 'proteger_is_admin()',
                           'update_updated_at()', 'quiz_aujourdhui()', 'quiz_duree()', 'quiz_texte_indice(text)'] loop
    begin
      execute 'alter function public.' || f || ' set search_path = public';
    exception when others then raise notice '% ignoré : %', f, sqlerrm;
    end;
  end loop;
end $$;

-- Vérification
select 'déclencheur' as quoi, event_object_table || ' · ' || trigger_name as nom
  from information_schema.triggers
 where trigger_schema = 'public' and trigger_name in ('messages_seul_seen', 'user_cards_seul_seen', 'proteger_deals')
union all
select 'règle', tablename || ' · ' || policyname from pg_policies
 where policyname in ('Pas de notification à qui m''a bloqué', 'Admins suppriment les posts', 'Admins suppriment les notes de film')
order by 1, 2;
