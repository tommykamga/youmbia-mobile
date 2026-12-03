# MOD-01 — LOT 0 — Audit Trust & Safety (modération annonces)

**Date :** 2026-12-03  
**Périmètre :** READ-ONLY — aucune écriture PROD, aucun envoi, aucun commit.  
**Référence dépôt :** `/Users/tommy/APP TESKA/YOUMBIA`  
**Produit audité (sources) :** `youmbia-mobile`, `Youmbia-web`, migrations `youmbia-mobile/supabase`, preuves `docs/evidence/v5-02a-sql-qa`  
**Contexte confirmé utilisateur :** suspension manuelle `f4ac64ef-f612-4cf4-ae24-26352b66217e` (Expérience 17poro) `active → suspended` en base — **non modifiée** durant l’audit.

---

## 1. Executive summary

YOUMBIA dispose déjà d’une **base modération « classique »** : enum `listing_status` (5 valeurs), table `reports` + back-office `/admin/reports`, suspension admin via Web, garde-fous **client** (Mobile/Web) sur réactivation et duplication, RLS owner/admin, `is_admin()` sur `admin_users.email`.

**Lacunes critiques pour un programme T&S industrialisé :**

| Zone | Constat |
|------|---------|
| **Sécurité serveur listings** | Sur le **catalogue PROD reconstitué** (nov. 2026), il **n’existe pas** de trigger `guard_listing_lifecycle_owner` — la migration `20261101080731_v5_02a` est **qualifiée en local uniquement**, **déploiement PROD non prouvé** dans cet audit. Risque : contournement réactivation `suspended → active` via API directe (anciennes apps / PostgREST). |
| **Back-office** | UI riche (liste signalements, filtres, suspension/réactivation admin, boost, ban) mais **`REPORT_STATUS_WRITES_ENABLED = false`** → file signalements en **lecture seule** ; auto-modération `action_taken` **inactive**. |
| **Signalements** | **Deux canaux** : Web → `public.reports` ; Mobile → `public.listing_reports` (types générés) — **admin ne lit que `reports`** → signalements mobile potentiellement **invisibles** au BO. |
| **Automatisation** | Pas de pipeline modération IA, pas de shadow mode, pas de notification suspension dédiée ; lifecycle email Resend orienté **growth**, pas T&S. |
| **Juridique** | CGU **sommaires** in-app (`Youmbia-web/app/(main)/(public)/conditions/page.tsx`) — mapping motif → sanction à construire avec validation juridique. |

**Verdict audit :** `MOD01_LOT0_PARTIAL`  
**GO LOT 1 :** `GO conditionnel` — après preuve catalogue PROD (trigger V5-02A + réconciliation migrations) et décision sur unification des signalements.

**Auto-évaluation qualité :** **7,5 / 10** — exhaustivité code + preuves SQL locales solides ; **non mesuré en direct** : état migration PROD post-03/12/2026, contenu table `listing_reports`, comportement binaires stores antérieurs à 5.x.

---

## 2. Baseline Git et environnements audités

### Dépôts actifs (pilotage `00-PILOTAGE-YOUMBIA/01-DEPOTS-ET-WORKTREES.md`)

| Dépôt canonique | Workspace audité | Branche | HEAD | État working tree |
|-----------------|------------------|---------|------|-------------------|
| `youmbia-mobile/.git` | `youmbia-mobile` | `feat/marketing-command-center-v2-1-lifecycle` | `55d7f4917f5446df6f84483eb5739073e3296451` | 26 entrées non commitées (hors rapport) |
| `Youmbia-web/.git` | `Youmbia-web` | `feat/mcc-premium-ux-v2` | `36e3203b81b4ac49cb97ad55ae3a8cf7a45e6a29` | 22 entrées non commitées |
| `youmbia-image-worker/.git` | non approfondi (hors périmètre modération annonces) | `main` | `85582188a8cb` | modifié |

**Référence schéma PROD (lecture seule, nov. 2026) :** `docs/evidence/v5-02a-sql-qa/baseline-reconstructed.sql` + `consolidation-results.json` (projet `ainzxommczlyjhymuwgu`, **sans lignes métier importées**).

**Environnements nommés dans la doc (non connectés durant l’audit) :** PROD `ainzxommczlyjhymuwgu`, QA `wagvrytcguutgbjzhvak`.

**Mobile distribué (repo) :** `app.json` version `5.0.0` (build iOS `5`) — branches feat 5.2 / 5.3 présentes en worktrees ; **compatibilité binaires store vs HEAD non vérifiée**.

### Gate Git (début = fin)

- Aucun fichier applicatif modifié par l’agent.
- Seul livrable ajouté : `docs/trust-safety/MOD01_LOT0_AUDIT.md`.
- `git diff --stat HEAD` inchangé sur les deux dépôts vs début de session.

---

## 3. Cartographie de l’existant

```mermaid
flowchart LR
  subgraph clients
    M[Mobile RN]
    W[Web Next.js]
  end
  subgraph data
    L[(listings)]
    R[(reports)]
    LR[(listing_reports)]
    AU[(admin_users)]
  end
  subgraph ops
  BO["/admin/reports + MCC"]
  end
  M -->|discovery active| L
  M -->|signalement| LR
  W -->|signalement| R
  W -->|modération status| L
  BO --> R
  BO --> L
  AU -->|is_admin| BO
```

| Composant | Rôle modération | Fichiers / objets clés |
|-----------|-----------------|------------------------|
| Statut annonce | Cycle de vie | `listing_status`, `src/lib/listingStatus.ts`, `Youmbia-web/lib/listingStatus.ts` |
| RLS listings | Public `active`(+`published` legacy), owner CRUD, admin ALL | `baseline-reconstructed.sql` policies L7950–7956 |
| Boutiques | `shops.status` + trigger `enforce_shop_status_rules` | `20260527200000_shops_status_v1.sql` |
| Signalements BO | Table `reports`, statuts enum | `Youmbia-web/lib/data/reports.ts` |
| Signalements Mobile | Table `listing_reports` | `src/services/reports/submitReport.ts` |
| RPC système | `create_system_report_for_listing` | `baseline-reconstructed.sql` L1086–1101 |
| Admin auth | `is_admin()` JWT email ↔ `admin_users` | L1917–1929 |
| Lifecycle email | Resend via Edge `send-lifecycle-email` | `supabase/functions/send-lifecycle-email/` |
| MCC | Dashboard marketing admin | `Youmbia-web/app/(admin)/admin/marketing/` |

---

## 4. Audit Supabase et sécurité

### 4.1 Table `public.listings` (PROD reconstituée)

**Colonnes principales :** `id`, `user_id`, `title`, `description`, `price`, `city`, `category_id`, `status` (`listing_status`), `created_at`, `updated_at`, `views_count`, `contact_clicks_count`, `condition`, `brand`, `model`, `boosted`, `urgent`, `district`, `is_category_suspicious`, `shop_id`, `sold_at`, `sale_cycle_started_at`, `renewed_at`, `last_published_at` (GENERATED).

**Indexes discovery :** multiples index partiels `WHERE status = 'active'` (ex. `listings_active_last_published_at_idx`).

**Triggers listings (PROD reconstituée, L7854–7861) :** `set_renewed_at`, `set_sale_cycle`, marketing/lifecycle/saved-search — **sans** `listings_guard_lifecycle_owner`.

### 4.2 Statuts et transitions

| Statut | Discovery publique | Fiche détail publique | Vendeur réactive | Admin |
|--------|-------------------|----------------------|------------------|-------|
| `active` | Oui | Oui | — | suspend/hidden |
| `hidden` | Non | Non (app) | → `active` | oui |
| `sold` | Non | Owner only | → `active` | oui |
| `draft` | Non | Owner only | publish flow | oui |
| `suspended` | Non | Non (`canViewerAccessListingDetail` false sauf owner via RLS + app gate) | **Client interdit** ; **DB PROD sans V5-02A : non prouvu** | → `active` |

**Migration cible V5-02A** (`20261101080731_v5_02a_listing_lifecycle_owner_guards.sql`) : trigger `guard_listing_lifecycle_owner` — interdit vendeur `suspended→active`, insert `sold/suspended`, etc. ; autorise **édition contenu** même suspendu (même statut). Qualification : **67/67 PASS** (`docs/V5-02A-LOCAL-VALIDATION.md`, `test-results.json`). **Apply PROD : NON DOCUMENTÉ dans le dépôt.**

**Shops :** `enforce_shop_status_rules` — parité attendue listings **seulement après V5-02A PROD**.

### 4.3 RLS & rôles

- **Public SELECT listings :** `status IN ('active','published')` (`listings_public_select_published`).
- **Owner :** SELECT/INSERT/UPDATE/DELETE sur ses lignes — **inclut `suspended`** (owner voit l’annonce en « Mes annonces »).
- **Admin :** `listings_admin_all` via `is_admin()`.
- **`is_admin()` :** `SECURITY DEFINER`, `row_security off`, email JWT ∈ `admin_users` — **pas de MFA DB** ; dépend de la liste `admin_users` et de la sécurité Auth.
- **`reports` :** insert auth (reporter = uid) ; select/update admin.
- **`create_system_report_for_listing` :** `SECURITY DEFINER`, remplace signalements système `reporter_user_id IS NULL` ; **GRANT EXECUTE à `anon` et `authenticated`** (baseline L9237–9238) — surface à durcir (qui peut appeler, rate-limit RPC).

### 4.4 Signalements & historique

| Table | Usage | Historique statut | Audit |
|-------|-------|-------------------|-------|
| `reports` | Web signalement + BO | `report_status` | EXISTING |
| `listing_reports` | Mobile `submitReport` | non lu dans BO | **PARTIAL / UNSAFE** (fragmentation) |
| `conversation_reports` | Mobile conversations | RLS own insert | EXISTING (`20260903220000`) |
| `shop_reports` | — | — | EXISTING (schéma) |

**Pas de table d’audit modération dédiée** (qui a suspendu, motif structuré, horodatage) — seulement `listings.status` et `reports.status`.

### 4.5 Contournements évalués

| Vecteur | Mitigation actuelle | Écart |
|---------|---------------------|-------|
| Réactivation suspendue | Client Mobile/Web | **P0 si V5-02A absent en PROD** |
| Duplication annonce suspendue | `canSellerDuplicateListing` = false | OK client ; nouvelle annonce possible manuellement (contenu) — **métier accepté** |
| Republication même id | Transition status | OK si trigger serveur |
| Images suspendues | Storage policy lie lecture publique à listing `active/published` | OK public ; owner via bucket path = `auth.uid()` |
| Favoris / search / home | Filtre `status = 'active'` (+ RPC discovery) | OK (`getPublicListings.ts`) |
| Conversations | Contract test : pas de filtre status listing | **PARTIAL** — conversations restent visibles (attendu produit ?) |
| Deep link `/annonce/{id}` | `getListingById` refuse non-active sauf sold/draft owner | Suspendu → message indisponible pour tiers |

### 4.6 Migrations versionnées vs PROD

- **461 contrôles catalogue** : 460 exact, 1 équivalent sans impact logique (`consolidation-results.json`).
- **Migrations locales non prouvées en PROD** (dans le lot nov. 2026) : **V5-02A/B/C**, V5-03B discovery, V5-04 contacts trust, lifecycle marketing, etc. (40 fichiers sous `supabase/migrations/`).
- **Suspension du 03/12/2026** prouvée par l’exploitant, **pas re-jouée** — compatible avec action admin (dashboard ou BO) même sans V5-02A.

---

## 5. Audit back-office

**Back-office réel :** `Youmbia-web` — route groupe `app/(admin)/admin/` (`layout.tsx` → `requireAdmin()`).

| Fonctionnalité | Statut | Preuve |
|----------------|--------|--------|
| Liste signalements | EXISTING | `admin/reports/page.tsx`, `lib/data/reports.ts` |
| Recherche / filtre status & motif | EXISTING | `AdminReportFilters.tsx` |
| Détail (titre, vendeur, message) | EXISTING | `page.tsx` |
| Changement statut signalement | **UNSAFE / désactivé** | `reportStatusPolicy.ts` : `REPORT_STATUS_WRITES_ENABLED = false` |
| Auto-modération `action_taken` | PARTIAL (code) / **inactif** | `applyActionTakenModeration` dans `actions.ts` |
| Suspension / réactivation annonce | EXISTING | `ListingModerationButtons.tsx` + `updateListingStatusAction` |
| Masquage (`hidden`) | EXISTING | idem |
| Boost | EXISTING | `ListingBoostButtons.tsx` |
| Ban vendeur | EXISTING | `BanUserButton.tsx` |
| Motifs modération structurés | MISSING | raison libre / codes reports hétérogènes |
| Historique modération | MISSING | pas de ledger |
| Contestations / recours | MISSING | — |
| Notifications vendeur (suspension) | MISSING | pas de campagne lifecycle T&S |
| Gestion droits admin | PARTIAL | `admin_users` + `is_admin()` ; pas d’UI gouvernance |
| MCC Marketing | EXISTING (hors T&S) | `admin/marketing/*` |

**Design system réutilisable :** `Button`, `Badge`, `Card`, tokens Youmbia — **enrichir l’existant**, pas second BO.

---

## 6. Audit mobile et Web

### Publication / modification

| Parcours | Source | Filtre visibilité |
|----------|--------|-------------------|
| Home / discovery | `get_v5_discovery_listing_ids` + fallback | `active` |
| Recherche | `searchListings.ts` | `active` |
| Catégories | idem feed | `active` |
| Profil vendeur public | listings public select | `active` |
| Favoris | fetch + filtre actif | `active` (contract tests) |
| Mes annonces | owner RLS | tous statuts |
| Fiche détail | `getListingById` | suspendu : owner via RLS ; tiers bloqués app |
| Édition | `getListingForEdit` | owner tous statuts — **contenu modifiable si suspendu** (aligné V5-02A) |
| Dupliquer | `buildListingDuplicateDraft` | **interdit si suspended** |
| Web « supprimer » annonce | `deleteMyListingAction` | passe en **`suspended`** (sémantique suppression logique) — `listingLifecycle.ts` autorise transition vers `suspended` côté client |

### Acteurs

| Action | Vendeur | Acheteur | Admin |
|--------|---------|----------|-------|
| Voir suspendue (liste perso) | Oui (RLS) | Non | Oui |
| Voir fiche suspendue | Non (app gate) | Non | Oui (RLS admin / BO) |
| Réactiver | **Non** (client) | — | Oui (`updateListingStatusAction`) |
| Modifier texte/photos | Oui (si DB autorise update même status) | — | Oui |
| Dupliquer | Non | — | — |
| Signaler | `listing_reports` | idem | — |

### Caches / images

- Signed URLs cache 1h (`listingImageUrl.ts`).
- **Ne pas toucher** pagination Home RPC / loaders (instruction respectée).

### Régression performance

- Ajout trigger V5-02A : **faible coût** (BEFORE ROW) — à valider en staging.
- Unification signalements : impact requêtes BO modéré.

### Stores

Apps **4.7.x / 5.0** sans garde-fous client récents : **risque P0** tant que V5-02A non déployé — **NOT VERIFIED** par test store binaire.

---

## 7. Audit MCC / Resend / notifications

| Élément | Rôle actuel | Réutilisable T&S |
|---------|-------------|------------------|
| `send-lifecycle-email` | Campagnes growth (`welcome_h0`, `weekly_discovery`, …) | Infrastructure (claim, retry, DRY_RUN) — **PAS** templates suspension |
| `lifecycle-email-webhook` | Délivrabilité Resend | Oui (journalisation) |
| MCC UI | Quotas, campagnes, kill switches marketing | Patterns UI + gouvernance flags |
| `record_v5_contact_intent` | Rate limit contact (60/min) | Modèle rate-limit — **pas publication** |
| Push `send-message-push` | Messages | Hors suspension |
| i18n FR lifecycle | Templates `_shared/lifecycleTemplates.ts` | À étendre EN/FR pour T&S |

**Absents pour T&S :** notification suspension, demande de correction, réactivation, réponse contestation, file persistante modération, idempotence événements sanction.

**Secrets :** non lus ni exposés.

---

## 8. Audit des règles de publication

**Documents applicables identifiés :**

| Document | Emplacement | Contenu modération |
|----------|-------------|-------------------|
| Conditions d’utilisation | `Youmbia-web/.../conditions/page.tsx` + mobile `app/terms.tsx` → URL `youmbia.com/conditions` | Interdits : illégal, spam, fraude, doublons, tromperie ; droit de retrait ; suspension compte |
| Confidentialité | `confidentialite/page.tsx` | Mention modération / signalements |
| Motifs signalement UI | `src/constants/reportReasons.ts` | 8 codes (`scam`, `prohibited_product`, …) |

**Correspondance proposée (à valider juridiquement) :**

| Code UI | Règle CGU (extrait) | Traitement suggéré |
|---------|---------------------|-------------------|
| `prohibited_product` | Biens/services légaux | Suspension si confirmé ; sinon correction |
| `scam` | Fraude | Suspension + signalement |
| `duplicate` | Duplication interdite | Masquage / fusion ; correction |
| `misleading_price` | Contenu trompeur | Correction ou suspension |
| `abusive_content` | Ordre public | Suspension |
| `wrong_category` | Hors sujet | Correction |
| `unreachable_seller` | Qualité service | Escalade ops, pas auto-suspend |
| `other` | — | Revue humaine |

**Validation produit/juridique requise :** délais de recours, notification obligatoire, distinction **erreur corrigeable** vs **violation grave** — **non détaillé dans les CGU actuelles** (sommaire).

---

## 9. Audit des mécanismes automatiques

| Mécanisme | État |
|-----------|------|
| Validation métier publication | PARTIAL — quotas V5-02C en migration, guards draft |
| Anti-spam publication | MISSING |
| Rate limiting signalement | MISSING (mobile in-flight client only) |
| Détection doublons | MISSING (motif UI seulement) |
| Analyse texte / image | MISSING |
| Fraude | PARTIAL — trust score / `is_category_suspicious` colonne sans pipeline audité |
| Workers modération | MISSING |
| Cron modération | MISSING (hors lifecycle marketing) |
| Feature flags | EXISTING — lifecycle kill switch, MCC pause |
| Shadow mode sanctions | MISSING |

**`applyActionTakenModeration` (Web) :** à ≥3 `action_taken` → `hidden` si `active` ; `reports_count` profil ; **désactivé** avec les writes reports.

---

## 10. Matrice des écarts

| ID | P | Preuve | Objet / fichier | Impact | Reco | Lot | Dépendances |
|----|---|--------|-----------------|-----------|------|-----|-------------|
| E01 | **P0** | PROD baseline sans `listings_guard_lifecycle_owner` ; V5-02A local only | `20261101080731_*.sql`, `V5-02A-LOCAL-VALIDATION.md` | Réactivation suspendue via API | Déployer V5-02A + preuve `pg_trigger` PROD | **LOT 1** | Fenêtre maintenance SQL |
| E02 | **P0** | `create_system_report_for_listing` GRANT PUBLIC/anon/auth | `baseline-reconstructed.sql` ~L9237 | Abus signalements système | REVOKE + politique appelant service/admin | LOT 1 | Aucun |
| E03 | **P1** | Mobile `listing_reports` vs BO `reports` | `submitReport.ts`, `lib/data/reports.ts` | File modération incomplète | Vue unifiée ou dual-ingest + backfill | LOT 2 | Schéma PROD tables |
| E04 | **P1** | `REPORT_STATUS_WRITES_ENABLED=false` | `reportStatusPolicy.ts` | Aucun workflow signalement | Activer après audit transactionnel promis | LOT 2 | `docs/REPORT_STATUS_AUDIT_*` |
| E05 | **P1** | Pas notification suspension | lifecycle templates | Vendeur informé hors produit | Template + outbox event `listing_suspended` | LOT 3 | Resend, consent |
| E06 | **P1** | Pas ledger modération | — | Conformité / litiges | Table `listing_moderation_events` | LOT 2 | Juridique |
| E07 | **P2** | Pas codes sanction ↔ CGU | `conditions/page.tsx` | Ops incohérentes | Taxonomie `moderation_reason_code` | LOT 4 | Juridique |
| E08 | **P2** | `is_category_suspicious` non exploitée | colonne `listings` | Signal perdu | Brancher scoring async | LOT 5 | — |
| E09 | **P2** | Conversations liées listing suspendu | contract `listingSoldDiscovery` | UX / confiance | Politique produit + message | LOT 4 | — |
| E10 | **P3** | Historique MCC dans BO marketing | MCC UI | Confusion ops | Séparer nav T&S | LOT 6 | — |
| E11 | **P3** | CGU sommaires | conditions page | Risque légal | Texte complet + recours | LOT 6 | Juridique |

---

## 11. Architecture cible minimale recommandée

1. **Garde serveur unique** : trigger V5-02A (+ tests PROD) — vérité des transitions.
2. **Ingestion signalements unique** : `reports` enrichi OU vue `moderation_inbox` (Web + Mobile + système).
3. **Pipeline async** : publication immédiate → file `moderation_jobs` (shadow mode) → règles déterministes P0 → revue humaine cas ambigus.
4. **Sanctions** : `suspended` admin-only réactivation ; templates email ; ledger append-only.
5. **Kill switch / shadow** : flags `MOD_SHADOW_MODE`, `MOD_AUTO_SUSPEND_ENABLED` (défaut false).
6. **Réanalyse** : job sur `UPDATE` listing (hash contenu) ; invalider décisions obsolètes.
7. **Réutilisation** : BO `/admin/reports`, Edge lifecycle, MCC patterns — **pas de nouveau BO**.

---

## 12. Découpage LOTS 1 à 6

| Lot | Objectif | Livrables |
|-----|----------|-----------|
| **1 — Sécurité données** | V5-02A (+B si requis) PROD, durcissement RPC, preuve catalogue | Migration apply, runbook, test non-régression suspendue |
| **2 — Ops signalements** | Inbox unifiée, activer writes, ledger, suspension motivée | BO opérationnel, motifs structurés |
| **3 — Notifications** | Email suspension / correction / réactivation | Templates FR/EN, outbox |
| **4 — Règles & contenu** | Taxonomie ↔ CGU, parcours correction vendeur | Spec + UI légère |
| **5 — Automatisation shadow** | Scoring léger texte, doublons, rate limits | Worker + métriques |
| **6 — Juridique & recours** | CGU, contestation, clôture programme | Docs validées |

---

## 13. Critères d’acceptation et tests par lot

| Lot | AC | Tests |
|-----|-----|-------|
| 1 | Owner ne peut pas `suspended→active` via PostgREST ; admin peut ; annonce user confirmée reste suspendue | `v5_02a_listing_lifecycle_tests.sql` sur staging PROD-like ; spot JWT vendeur |
| 2 | Signalement mobile visible BO ; transition `open→action_taken` active auto-modération | E2E Web admin + insert mobile |
| 3 | Email envoyé une fois / suspension (idempotence) | DRY_RUN puis staging Resend |
| 4 | Chaque suspension a un `reason_code` | Audit SQL 100 % |
| 5 | Shadow : 0 suspension auto en mode shadow | Comparer logs vs décisions simulées |
| 6 | Parcours contestation tracé | Test manuel + export ledger |

---

## 14. Dépendances, décisions et blockers

| Type | Item |
|------|------|
| **Blocker** | Preuve **live** que `20261101080731` est appliquée en PROD (ou GO maintenance). |
| **Décision** | Unifier `listing_reports` → `reports` vs vue fédérée. |
| **Décision** | Conversations sur annonces suspendues : fermer vs lecture seule. |
| **Décision** | Vendeur peut-il éditer une suspendue pour « corriger » avant recours ? (V5-02A = oui côté DB) |
| **Juridique** | Texte CGU complet, délais, opposabilité des motifs. |
| **Dépendance** | `docs/REPORT_STATUS_AUDIT_PLAN.md` (Web) pour réactivation writes. |

---

## 15. Verdict final

| Critère | Résultat |
|---------|----------|
| Verdict audit | **`MOD01_LOT0_PARTIAL`** |
| GO LOT 1 | **`GO conditionnel`** — exécuter lot sécurité dès validation catalogue PROD + plan rollback |
| NO-GO global T&S prod | Tant que E01 ouvert et E03/E04 non traités |

### Gate final (obligatoire)

| Contrôle | OK |
|----------|-----|
| Aucun fichier applicatif modifié | ✓ |
| Aucune config / migration / écriture distante | ✓ |
| Aucun email / push | ✓ |
| Aucun commit / push | ✓ |
| Aucun secret exposé | ✓ |
| Annonce `f4ac64ef-…` non touchée | ✓ |
| Git initial = final (hors ce rapport) | ✓ |

### Auto-évaluation 7,5/10 — justification

- **(+)** Cartographie repos, RLS, parcours mobile/web, BO, preuves V5-02A locales, matrice P0–P3, architecture cible.
- **(−)** Pas de requête PROD live post-suspension 03/12 ; état exact `listing_reports` ; binaires store anciens ; contenu juridique complet hors site.

---

**STOP — Attendre validation explicite avant tout développement LOT 1+.**