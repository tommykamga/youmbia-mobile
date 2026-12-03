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

## PROD

- **Aucune écriture PROD** dans le cadre MOD-01.
- Procédure documentée ici ; exécution uniquement après GO explicite et fenetre maintenance.