# MOD-01 — LOT 0 BIS — Gate complémentaire (Trust & Safety)

**Date :** 2026-12-03  
**Suite de :** [`MOD01_LOT0_AUDIT.md`](./MOD01_LOT0_AUDIT.md)  
**Périmètre :** READ-ONLY — aucune mutation PROD, aucun commit, aucun secret exposé.  
**PROD cible :** projet Supabase **Youmbia** `ainzxommczlyjhymuwgu` (région `eu-west-1`, host `db.ainzxommczlyjhymuwgu.supabase.co`). Connexion via Supabase CLI lien actif + rôle `cli_login_postgres` (catalogue PostgreSQL uniquement).

**Annonce témoin (non modifiée) :** `f4ac64ef-f612-4cf4-ae24-26352b66217e`.

---

## 1. Baseline Git initiale et finale

| Dépôt | Branche | HEAD | Δ audit |
|-------|---------|------|---------|
| `youmbia-mobile` | `feat/marketing-command-center-v2-1-lifecycle` | `55d7f4917f5446df6f84483eb5739073e3296451` | inchangé |
| `Youmbia-web` | `feat/mcc-premium-ux-v2` | `36e3203b81b4ac49cb97ad55ae3a8cf7a45e6a29` | inchangé |

**Fichiers créés depuis LOT 0 :** `docs/trust-safety/MOD01_LOT0_AUDIT.md`, `docs/trust-safety/MOD01_LOT0_BIS_GATE.md` (seuls livrables agent). Aucun fichier applicatif / config / migration modifié.

---

## 2. Preuve catalogue PROD V5-02A

### Méthode

- Requêtes **SELECT** sur catalogues `pg_proc`, `pg_trigger`, `pg_policies`, `information_schema` (transaction `READ ONLY`).
- **Non exécuté :** DML, tests de transition sur lignes, lecture `supabase_migrations.schema_migrations` (refus `permission denied for schema supabase_migrations`).
- **Non exécuté :** `SELECT` sur lignes `public.listings` / `public.reports` (refus `permission denied for table` pour le rôle CLI).
- Référence locale : migration `supabase/migrations/20261101080731_v5_02a_listing_lifecycle_owner_guards.sql` SHA-256 = `8583bf0b698fc97e6b6181d001c5a7607e4ad8a34ea2507650b8fec2203366e3` (identique à `docs/evidence/v5-02a-sql-qa/test-results.json`).

### Résultats (2026-12-03, live)

| # | Contrôle | Résultat |
|---|----------|----------|
| 1 | Migration `20261101080731` dans l’historique distant | **NOT VERIFIED** (schéma `supabase_migrations` inaccessible au rôle CLI) |
| 2 | Fonction `public.guard_listing_lifecycle_owner` | **Présente** — owner `postgres`, `SECURITY INVOKER` (`prosecdef = f`), `md5(definition) = 37adefe3c6d1ffb9e34a08887543d509`, longueur 1995 |
| 3 | Définition déployée | Marqueurs attendus V5-02A : phrase `Transition annonce interdite pour le vendeur` **oui**, `is_admin()` **oui**, transition `draft → active` **oui**, mention `suspended` **oui** |
| 4 | Trigger associé | **Présent et actif** (`tgenabled = O`) : `listings_guard_lifecycle_owner` **BEFORE INSERT OR UPDATE** sur `public.listings` → `guard_listing_lifecycle_owner()` |
| 5 | Couverture | Table **`public.listings`** ; événements **INSERT, UPDATE** (chaque ligne). Cohérent avec les 67/67 tests locaux (matrices vendeur/modérateur). |
| 6 | RLS `listings` | `listings_public_select_published` (SELECT, `active`/`published`), `listings_owner_{select,insert,update,delete}`, `listings_admin_all` |
| 7 | Privilèges statut | Owner : **UPDATE** autorisé par policy mais **transition bloquée par trigger** ; admin : bypass trigger via `is_admin()` ou rôles `service_role` / `postgres` dans la fonction |
| 8 | `is_admin()` | **Présent**, `SECURITY DEFINER`, `md5 = 582a5c904ee6eedac980602a1610c722`, owner `postgres` |
| 9 | Chemins alternatifs | Voir §3 ; trigger actif réduit le risque réactivation vendeur. **Reste :** `create_system_report_for_listing` exécutable par `anon` **et** `authenticated` (preuve ci-dessous). |
| 10 | Correspondance migration locale ↔ PROD | **Protection effective démontrée par objets catalogue** (fonction + trigger + policy `listing_images_owner_select` également déployée). **Ledger migration :** non prouvé. PROD porte aussi des objets **post-02A** (`listings_guard_publication_protocol`, `listings_record_first_publication`, …) absents du snapshot nov. 2026 — PROD **plus avancée** que le baseline reconstitué du LOT 0. |

**Preuve SQL minimale (extraits catalogue, sans corps complet) :**

```sql
-- Trigger (PROD)
CREATE TRIGGER listings_guard_lifecycle_owner
  BEFORE INSERT OR UPDATE ON listings
  FOR EACH ROW EXECUTE FUNCTION guard_listing_lifecycle_owner();

-- ACL (PROD)
SELECT has_function_privilege('anon', 'public.create_system_report_for_listing(uuid,text,text)', 'EXECUTE');      -- true
SELECT has_function_privilege('authenticated', 'public.create_system_report_for_listing(uuid,text,text)', 'EXECUTE'); -- true
```

**Reprise tests locaux 67/67 :** toujours valides comme qualification de la migration fichier `8583bf0b…` ; le catalogue PROD confirme que **la même protection est installée** (preuve indépendante du snapshot SQL d’oct./nov.).

**Correction LOT 0 :** l’écart « trigger absent en PROD » fondé sur `baseline-reconstructed.sql` est **réfuté** par lecture catalogue live du 2026-12-03.

---

## 3. Verdict sécurité P0

| Sous-périmètre | Verdict | Motif |
|----------------|---------|--------|
| **V5-02A lifecycle (réactivation vendeur)** | **SAFE** | Fonction + trigger actifs sur `listings`, sémantique alignée migration qualifiée. |
| **Ledger migration 20261101080731** | **NOT VERIFIED** | Pas d’accès `supabase_migrations` en lecture. |
| **RPC `create_system_report_for_listing`** | **UNSAFE** | `EXECUTE` pour `anon` et `authenticated`. |
| **Signalements mobile → `listing_reports`** | **UNSAFE** | `to_regclass('public.listing_reports')` = **NULL** en PROD ; seul `public.reports` existe. |
| **GLOBAL P0 (programme T&S)** | **PARTIAL SAFE** | Lifecycle serveur OK ; signaux / ingestion modération encore exposés ou cassés. |

---

## 4. Matrice `reports` / `listing_reports`

| Dimension | `public.reports` (PROD **confirmé**) | `public.listing_reports` (code mobile) |
|-----------|--------------------------------------|----------------------------------------|
| Existence PROD | **Oui** (`regclass = reports`) | **Non** (`regclass` NULL, 2026-12-03) |
| Colonnes clés (types générés) | `id`, `listing_id`, `reporter_user_id`, `reason`, `message`, `status` (`report_status`), `created_at` | `id`, `listing_id`, `user_id`, `reason`, `created_at` — **types dans** `src/types/database.ts` (probablement **génération stale** ou autre env.) |
| Statuts | `open`, `reviewed`, `action_taken`, `dismissed` | Aucun (pas de table PROD) |
| Déclarant | `reporter_user_id` | `user_id` (sémantique équivalente) |
| Message libre | `message` nullable | Absent |
| Default statut | `open` (insert Web explicite) | N/A |
| RLS PROD (catalogue) | `reports_authenticated_insert`, `reports_admin_select`, `reports_admin_update` | — |
| Producteur | Web `createReportAction` → `reports` | Mobile `submitReport.ts` → `listing_reports` |
| Consommateur BO | `getReports()` → `reports` | **Non lu** |
| Volumétrie PROD | **NOT VERIFIED** (pas de SELECT données via rôle CLI) | N/A |
| Risque duplication | Signalements **indépendants** = lignes distinctes (souhaitable) | Double écriture si table recréée sans file unifiée |
| Clôture | Statut `reports.status` (writes **désactivés** côté app) | — |

**Différence sémantique majeure :** Mobile cible une table **inexistante** en PROD ; Web cible la table **opérationnelle** du back-office.

---

## 5. Architecture d’unification recommandée (décision retenue)

**Choix :** **RPC administrative unifiée en lecture** + **écritures inchangées à court terme côté source**, avec **correction d’écriture mobile vers `reports`** en LOT 1C (sans fusion destructive).

**Pourquoi pas une vue seule :** une vue `UNION` sur `listing_reports` vide côté PROD n’apporte rien tant que la table n’est pas provisionnée ; le goulot est l’**INSERT mobile cassé**.

**Pourquoi pas double écriture :** risque de double sanction et d’incohérence de statuts.

### Design minimal LOT 1C (spec uniquement)

1. **`admin_list_moderation_reports(p_status, p_reason, p_limit, p_offset)`** — `SECURITY DEFINER`, `is_admin()` obligatoire, retourne :
   - colonnes normalisées : `id`, `source` (`'reports' | 'listing_reports'`), `listing_id`, `reporter_user_id`, `reason`, `message`, `status`, `created_at`.
   - **Phase 1 :** `SELECT` uniquement depuis `reports` (PROD actuel).
   - **Phase 2 (compat) :** si `listing_reports` est recréée pour anciennes apps, `UNION ALL` avec `source`.
2. **Identifiant source :** paire `(source, id)` exposée au BO — **ne pas fusionner** deux signalements distincts sur la même annonce.
3. **Déduplication :** interdite entre utilisateurs ; optionnel filtre d’affichage « regrouper par `listing_id` » **UI seulement**.
4. **Répercussion action admin :** une action sur le signalement **A** met à jour **uniquement** la ligne A ; la modération listing (`suspended`) passe par **action dédiée** (`updateListingStatusAction`) avec motif — pas via `action_taken` tant que writes reports bloqués.
5. **Anti double sanction :** avant `hidden`/`suspended`, vérifier `listings.status` actuel (idempotent).

**Compatibilité anciennes mobiles :** conserver le nom `listing_reports` comme table **legacy optionnelle** (lecture seule / trigger miroir vers `reports`) **seulement si** des binaires en store exigent encore l’ancienne table — **à confirmer par analytics version**. Chemin principal : mobile récent → `reports`.

---

## 6. Audit ciblé back-office `/admin/reports`

| Élément | Évaluation | Référence |
|---------|------------|-----------|
| Suspension / réactivation | **EXISTING** — `updateListingStatusAction` : `requireAdmin` côté session + `isAdminUser()`, `UPDATE listings.status` via client serveur | `Youmbia-web/app/(admin)/admin/reports/actions.ts` L89–116 |
| Contrôle serveur listing | **PARTIAL** — garde admin **applicative** ; **effectif** si JWT admin + RLS `listings_admin_all` ; transitions vendeur bloquées en DB (V5-02A PROD) | catalogue PROD |
| Motif suspension | **MISSING** — aucun champ obligatoire | actions.ts |
| Historique modération | **MISSING** | — |
| Erreurs | Messages directs PostgREST | actions.ts |
| `action_taken` / auto-modération | **CODE PARTIAL, RUNTIME OFF** — `applyActionTakenModeration` (incrément `reports_count`, `hidden` si ≥3 `action_taken`, flag vendeur) **jamais appelé** car `updateReportStatusAction` → `rejectReportStatusWrite()` | `reportStatusPolicy.ts`, `docs/REPORT_STATUS_AUDIT_PLAN.md` |
| `REPORT_STATUS_WRITES_ENABLED = false` | **Justification documentée** : transitions non atomiques, risque incohérence statut / effets modération ; proposition RPC `admin_set_report_status` + audit **non déployée** | REPORT_STATUS_AUDIT_PLAN § Diagnostic, Verdict **NO-GO** prod |
| Boost / ban | **Isolés** — mêmes garde-fous admin ; ban = `profiles.is_banned` + option `hidden` sur actives du vendeur | actions.ts L122–188 |
| UI read-only | Bandeau `REPORT_STATUS_WRITE_DISABLED_MESSAGE` | `page.tsx` |

**LOT 2 — à conserver :** layout `requireAdmin`, liste/filtres, `ListingModerationButtons`, boutons boost/ban (avec revue idempotence). **À compléter :** motif obligatoire, ledger, RPC statuts, inbox unifiée, réactivation writes **après** transaction SQL validée.

**Instruction respectée :** aucune activation de flag, pas de suspension via `action_taken`.

---

## 7. Visibilité annonce suspendue `f4ac64ef-…`

| Surface | Exécuté PROD | Conclusion |
|---------|----------------|------------|
| Statut en base | **NON** (SELECT données refusé rôle CLI) | **Constat externe utilisateur** : `suspended` — **accepté comme témoin**, non revalidé SQL |
| Home / discovery RPC | **NON** (`permission denied` sur `get_v5_discovery_listing_ids` pour rôle CLI) | **Par code** : RPC et feeds filtrent `active` — suspendue **exclue** |
| Recherche / catégories | Non exécuté HTTP | **Par code** : `.eq('status','active')` |
| Profil vendeur public | Non exécuté | **Par code** : SELECT public = actives |
| Favoris | Non exécuté | **Par code** : actives |
| Lien direct / détail public | Non exécuté | **Par code** : `canViewerAccessListingDetail` refuse `suspended` (sauf owner via RLS + app) |
| Propriétaire « Mes annonces » | Non exécuté | **Par code** : RLS owner SELECT tous statuts |
| Images publiques | Catalogue PROD : policy published only | Storage / `listing_images_public_select_published_listing` — **pas d’accès public** si non active |
| Images owner | **PROD** : `listing_images_owner_select` présent | Owner peut lire métadonnées images suspendue |
| Caches client | Non exécuté | TTL signed URLs 1h — risque résiduel **P3** |

---

## 8. Matrice des règles de publication

Sources contractuelles : `Youmbia-web/app/(main)/(public)/conditions/page.tsx` (règles publication, modération, suspension compte) ; `confidentialite/page.tsx` (traitement signalements) ; motifs UI `src/constants/reportReasons.ts`. **Pas d’invention** de règle non écrite.

| Motif technique | Libellé FR | Libellé EN (proposition UI, non contractuel) | Règle contractuelle existante | Action proposée (sans auto-sanction) | Validation requise |
|-----------------|------------|---------------------------------------------|------------------------------|--------------------------------------|-------------------|
| `prohibited_product` | Produit interdit | Prohibited item | Biens/services **légaux** ; contenus **illégaux** interdits | Demande correction ou suspension admin si manifeste | Juridique + produit |
| `scam` | Arnaque | Scam / fraud | **Fraude** interdite | Suspension admin + examen | Juridique |
| `misleading_price` | Prix trompeur | Misleading price | Contenus **trompeurs** interdits | Correction demandée ; suspension si récidive | Produit |
| `wrong_category` | Mauvaise catégorie | Wrong category | Annonces **hors sujet** (implicite qualité) | Correction catégorie | Produit |
| `duplicate` | Annonce en double | Duplicate listing | **Duplication** interdite | Masquage doublon / fusion manuelle | Produit |
| `unreachable_seller` | Vendeur injoignable | Unreachable seller | *(non explicite dans CGU sommaire)* | Escalade support, pas suspension auto | **Juridique** |
| `abusive_content` | Contenu abusif | Abusive content | Contenus contraires à l’**ordre public** ; contenus inappropriés (motifs UI) | Suspension si grave ; sinon avertissement | Juridique |
| `other` | Autre | Other | Droit de **refuser / retirer** toute annonce | Revue humaine | Produit |

**Erreur corrigeable :** `wrong_category`, faute manifeste, prix incohérent sans intention frauduleuse. **Violation :** `scam`, `prohibited_product`, contenu illégal, fraude manifeste.

---

## 9. Plan LOT 1 définitif

### LOT 1A — Sécurité lifecycle

| Item | Contenu |
|------|---------|
| État PROD | V5-02A **déjà déployée** (trigger actif) |
| Travail restant | (1) **Prouver** migration ledger quand accès postgres service ; (2) **durcir** `create_system_report_for_listing` (REVOKE `anon`/`authenticated` ou contrôle interne) ; (3) test PostgREST vendeur `suspended→active` **staging** (pas PROD) |
| Compat clients | Anciennes apps : trigger protège même si UI obsolète |
| Tests | Rejouer `v5_02a_listing_lifecycle_tests.sql` ; spot JWT vendeur sur staging |
| Rollback | `DROP TRIGGER listings_guard_lifecycle_owner` — **déconseillé** ; snapshot ACL avant tout durcissement RPC |
| Migrations | Aucune nouvelle pour trigger ; migration **séparée** pour ACL RPC |

**LOT 1A : GO** (durcissement RPC, pas redéploiement trigger sauf drift détecté).

### LOT 1B — Actions administratives

- RPC `admin_set_listing_moderation_status(p_listing_id, p_status, p_reason_code, p_note, p_expected_status)` — transaction unique, append `moderation_events`, idempotence même statut.
- Motif obligatoire, réactivation **admin-only** (déjà DB + UI).
- **Migrations à concevoir :** table `listing_moderation_events` (+ éventuellement enum `moderation_reason_code`) — **non créées ici**.

**LOT 1B : GO** (dépend modèle motif validé produit).

### LOT 1C — Signalements unifiés

1. **Corriger mobile** : `submitReport` → insert `reports` (`reporter_user_id`, `status: open`, mapper `message` depuis commentaire `other`).
2. **RPC inbox** admin (lecture unifiée + `source`).
3. Option legacy : table `listing_reports` **vide** + trigger INSTEAD OF **uniquement si** binaires store l’exigent encore.
4. Activer writes reports **seulement après** SQL UX-ADMIN-03 validé en staging.

**LOT 1C : GO** (priorité haute — fonctionnalité mobile signalement **cassée** vs PROD actuelle).

---

## 10. Blockers et décisions restantes

| Blocker | Owner |
|---------|-------|
| Accès lecture `supabase_migrations` / service role audit | Ops |
| Validation juridique motifs + recours | Juridique |
| Version minimale mobile en store pointant `listing_reports` | Produit / analytics |
| SQL `REPORT_STATUS_AUDIT_PROPOSAL.sql` staging | Backend |
| Tests HTTP discovery / anon sur annonce témoin | QA |

**Décisions :** conserver deux **noms** de table côté spec ; **une seule écriture** canonique `reports` ; pas de double sanction ; pas d’`action_taken` auto tant que atomique non livré.

---

## 11. Gate de non-modification

| Contrôle | OK |
|----------|-----|
| Aucune écriture / mutation PROD | ✓ |
| Annonce témoin non touchée | ✓ |
| Aucun email / push / SMS | ✓ |
| Aucun commit / push | ✓ |
| Aucun secret dans ce rapport | ✓ |
| Seuls livrables docs `MOD01_LOT0_*.md` | ✓ |

---

## 12. Auto-évaluation : **8,5 / 10**

| (+) | (−) |
|-----|-----|
| Catalogue PROD **live** pour P0 lifecycle (réfute LOT 0) | Ledger migrations non lu |
| ACL RPC et existences tables | Pas de SELECT ligne annonce / volumétrie reports |
| Décision d’architecture unification explicite | Pas de test HTTP bout-en-bout visibilité |
| Alignement avec 67/67 tests locaux | `listing_reports` absent — gravité mobile non mesurée en runtime |

---

## Verdict final

| Verdict global | **`MOD01_LOT0_BIS_PASS`** |
|----------------|---------------------------|
| P0 PROD (lifecycle V5-02A) | **SAFE** |
| P0 PROD (programme complet) | Voir §3 — RPC reports + mobile insert |
| LOT 1A | **GO** |
| LOT 1B | **GO** |
| LOT 1C | **GO** |
| Déploiement PROD (release T&S) | **NO GO** |

**STOP** — Attendre validation explicite avant développement LOT 1.