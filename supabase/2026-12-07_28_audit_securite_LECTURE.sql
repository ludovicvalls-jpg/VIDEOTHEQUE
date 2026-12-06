-- Audit de sécurité : LECTURE SEULE (ne modifie rien). 7 décembre 2026.
-- À exécuter dans Supabase → SQL Editor, puis copier le résultat (bouton « Copy » / export CSV)
-- et le coller à Claude : il vérifiera les règles d'accès qui ne sont pas dans le dépôt.
-- Une seule requête, une ligne par élément : rubrique | objet | détail.

with
regles as (
  select 'regle RLS' as rubrique,
         schemaname || '.' || tablename || ' · ' || policyname as objet,
         cmd || ' · ' || array_to_string(roles, ',') || ' · ' || case when permissive = 'PERMISSIVE' then 'permissive' else 'RESTRICTIVE' end
           || ' · using: ' || coalesce(qual, '-') || ' · check: ' || coalesce(with_check, '-') as detail
  from pg_policies
  where schemaname in ('public', 'storage')
),
rls as (
  select 'RLS activé ?' as rubrique, n.nspname || '.' || c.relname as objet,
         case when c.relrowsecurity then 'oui' else 'NON' end as detail
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind = 'r'
),
droits as (
  select 'droits table' as rubrique, table_name as objet,
         grantee || ' : ' || string_agg(privilege_type, ',' order by privilege_type) as detail
  from information_schema.role_table_grants
  where table_schema = 'public' and grantee in ('anon', 'authenticated')
  group by table_name, grantee
),
fonctions as (
  select 'fonction' as rubrique,
         p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' as objet,
         case when p.prosecdef then 'SECURITY DEFINER' else 'invoker' end
           || ' · search_path: ' || coalesce(array_to_string(p.proconfig, ','), 'NON DÉFINI')
           || ' · anon: ' || case when has_function_privilege('anon', p.oid, 'execute') then 'OUI' else 'non' end
           || ' · membres: ' || case when has_function_privilege('authenticated', p.oid, 'execute') then 'oui' else 'non' end as detail
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public'
),
vues as (
  select 'vue' as rubrique, c.relname as objet,
         coalesce(array_to_string(c.reloptions, ','), 'sans security_invoker') || ' · ' || left(pg_get_viewdef(c.oid, true), 600) as detail
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relkind = 'v'
),
declencheurs as (
  select 'déclencheur' as rubrique, event_object_table || ' · ' || trigger_name as objet,
         string_agg(event_manipulation, ',') || ' · ' || min(action_statement) as detail
  from information_schema.triggers
  where trigger_schema = 'public'
  group by event_object_table, trigger_name
),
seaux as (
  select 'stockage' as rubrique, id as objet,
         'public: ' || public || ' · taille max: ' || coalesce(file_size_limit::text, 'aucune') || ' · types: ' || coalesce(array_to_string(allowed_mime_types, ','), 'tous') as detail
  from storage.buckets
),
contraintes as (
  select 'contrainte' as rubrique, conrelid::regclass::text || ' · ' || conname as objet, pg_get_constraintdef(oid) as detail
  from pg_constraint
  where connamespace = 'public'::regnamespace and contype = 'c'
)
select * from regles
union all select * from rls
union all select * from droits
union all select * from fonctions
union all select * from vues
union all select * from declencheurs
union all select * from seaux
union all select * from contraintes
order by 1, 2;
