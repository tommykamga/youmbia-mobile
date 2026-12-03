# Habilitations modérateurs (MOD-01)

## Principes

- Table `listing_moderators` (email aligné sur `admin_users`).
- `is_listing_moderator()` = `is_admin()` **et** entrée dans `listing_moderators`.
- Aucun grant automatique à tous les admins marketing.
- Journal `listing_moderator_grant_events` (grant / revoke).

## Attribution (QA / exploitation)

1. Vérifier que l’email existe dans `admin_users`.
2. **Premier opérateur senior** : `can_manage_moderators = true` (SQL contrôlé, hors PROD sans GO).
3. RPC `admin_grant_listing_moderator(p_email, p_note)` — réservé aux modérateurs avec `can_manage_moderators`.
4. Contrôler : `SELECT public.is_listing_moderator();` avec JWT de l’admin (RPC HTTP).

## Révocation

1. RPC `admin_revoke_listing_moderator(p_email, p_note)`.
2. Vérifier refus immédiat des RPC modération, même session ouverte (re-test `is_listing_moderator()`).

## Session QA locale (Kong 56001 + PostgreSQL 55432)

- Comptes fictifs : `mod01-moderator-qa@youmbia.test`, `mod01-marketing-qa@youmbia.test` (mots de passe dans `mod01_lot2_release_browser_recipe.mjs`, jamais PROD).
- Le modérateur QA n’a **pas** `can_manage_moderators`.
- GoTrue reste sur la base Auth du stack Kong ; la base métier est **55432**. Pour que les mutations auditent (`listing_moderation_events.actor_admin_id` → `auth.users`), recopier le **`sub` JWT** (id `auth.users` Kong) dans `auth.users` de **55432** avec le même email.
- Si le JWT GoTrue a `role` vide : `UPDATE auth.users SET role = 'authenticated'` sur la base Auth Kong, puis reconnexion.

## PROD

- **Aucune écriture PROD** dans le cadre MOD-01.
- Procédure documentée ici ; exécution uniquement après GO explicite et fenetre maintenance.