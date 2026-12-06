-- Durcissement de sécurité (7 décembre 2026), après l'audit de la nuit.
-- À exécuter une fois dans Supabase → SQL Editor. Ne supprime ni ne modifie aucune donnée.
--
-- Toutes les contraintes sont posées « NOT VALID » : elles s'appliquent aux nouvelles lignes et aux
-- modifications, sans vérifier les lignes existantes (le script ne peut donc pas échouer à cause
-- d'anciennes données). Une colonne absente est simplement sautée (message « ignoré » dans l'onglet Messages).
--
-- 1. Types de notifications : seulement ceux que le site connaît. Sans cela, un membre malveillant
--    pouvait envoyer à n'importe qui une notification au « type » piégé (le site l'affiche désormais
--    sans risque, mais la base doit aussi refuser).
-- 2. Longueur maximale des textes écrits par les membres : empêche d'envoyer des messages, posts ou
--    pseudos de plusieurs mégaoctets (saturation de la base, pages qui ne s'affichent plus).
-- 3. Pseudos uniques (contre l'usurpation d'identité).

do $$
declare
  r record;
begin
  -- 1. Types de notifications
  begin
    alter table public.notifications drop constraint if exists notifications_type_connu;
    alter table public.notifications add constraint notifications_type_connu
      check (type is null or type in ('mention', 'note_comment', 'new_deal', 'wantlist_match', 'reaction', 'commentaire')) not valid;
    raise notice 'notifications.type : limité aux types connus';
  exception when others then raise notice 'notifications.type ignoré : %', sqlerrm;
  end;

  -- 2. Longueurs maximales (table, colonne, nombre de caractères)
  for r in select * from (values
      ('messages',           'content',      5000),
      ('posts',              'content',      5000),
      ('commentaires',       'content',      2000),
      ('film_note_comments', 'content',      5000),
      ('profiles',           'username',       30),
      ('profiles',           'bio',          1000),
      ('profiles',           'city',          120),
      ('profiles',           'conseiller_specialites', 300),
      ('profiles',           'letterboxd_username',     60),
      ('profiles',           'senscritique_username',   60),
      ('profiles',           'avatar_url',   2000),
      ('profiles',           'banner_url',   2000),
      ('collection',         'title',         300),
      ('collection',         'notes',        5000),
      ('collection',         'public_note',  5000),
      ('collection',         'shelf',         100),
      ('wantlist',           'title',         300),
      ('deals',              'title',         300),
      ('deals',              'merchant',      100),
      ('deals',              'url',          2000),
      ('signalements',       'motif',        1000),
      ('avis_membres',       'commentaire',  2000),
      ('seances',            'titre',         200),
      ('livres',             'titre',         300),
      ('notifications',      'deal_title',    300)
    ) as t(tab, col, maxi)
  loop
    begin
      if exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = r.tab and column_name = r.col) then
        execute format('alter table public.%I drop constraint if exists %I', r.tab, r.tab || '_' || r.col || '_longueur');
        execute format('alter table public.%I add constraint %I check (char_length(%I) <= %s) not valid',
                       r.tab, r.tab || '_' || r.col || '_longueur', r.col, r.maxi);
        raise notice '%.% : % caractères maximum', r.tab, r.col, r.maxi;
      else
        raise notice '%.% ignoré (colonne absente)', r.tab, r.col;
      end if;
    exception when others then raise notice '%.% ignoré : %', r.tab, r.col, sqlerrm;
    end;
  end loop;

  -- Pseudo : au moins 2 caractères visibles
  begin
    alter table public.profiles drop constraint if exists profiles_username_min;
    alter table public.profiles add constraint profiles_username_min
      check (username is null or char_length(trim(username)) >= 2) not valid;
  exception when others then raise notice 'profiles.username (minimum) ignoré : %', sqlerrm;
  end;

  -- 3. Pseudos uniques (sans tenir compte des majuscules) : personne ne peut prendre le pseudo
  --    d'un autre membre pour se faire passer pour lui. Aucun doublon au 7 décembre 2026.
  --    Le site ajoute un numéro si le pseudo choisi à l'inscription est déjà pris.
  begin
    create unique index if not exists profiles_username_unique on public.profiles (lower(username));
    raise notice 'profiles.username : pseudos uniques';
  exception when others then raise notice 'pseudos uniques ignoré (doublons existants ?) : %', sqlerrm;
  end;
end $$;

-- Vérification : les contraintes posées
select conrelid::regclass as table_, conname as contrainte
from pg_constraint
where connamespace = 'public'::regnamespace and (conname like '%\_longueur' or conname in ('notifications_type_connu', 'profiles_username_min'))
order by 1, 2;
